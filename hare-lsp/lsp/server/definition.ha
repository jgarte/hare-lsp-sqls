// Copyright 2025 Hugo Osvaldo Barrera
// SPDX-License-Identifier: ISC
// "Go to definition" feature implementation

use encoding::json;
use hare::ast;
use hare::module;
use log;
use lsp;
use memio;
use os;
use path;
use strings;

// Returns the location where a symbol is defined.
export fn handle_definition(cache: *document_cache, params: lsp::text_document_position_params) (json::value | lsp::error) = {
	log::printfln("Definition request for {}:{}:{}",
		params.text_document.uri, params.position.line, params.position.character);

	const uri = params.text_document.uri;
	const file_path = lsp::uri_to_path(uri)?;

	const ast = get_ast_by_uri(cache, uri)?;
	const content = get_content_by_uri(cache, uri)?;

	const qi = find_qualified_ident_at_position(file_path, params.position, content)?;
	defer free_qualified_ident(&qi);

	return handle_qualified_definition(ast, &qi, params.position, uri, content);
};

// Handle definition lookup for qualified identifiers (e.g., fmt::println).
fn handle_qualified_definition(
	ast: *hare::ast::subunit,
	qi: *qualified_ident,
	pos: lsp::position,
	uri: str,
	content: []u8,
) (json::value | lsp::error) = {
	const symbol_name: str = match (qi.qualifier) {
	case let module_alias: str =>
		if (qi.cursor_on_qualifier) {
			// Cursor is on the module alias (e.g., "fmt" in "fmt::println").
			yield module_alias;
		};
		// Cursor is on the symbol name (e.g., "println" in "fmt::println").
		return handle_cross_module_definition(ast, module_alias, qi.name, uri, content);
	case void =>
		// Unqualified identifier.
		yield qi.name;
	};

	// First, try finding the symbol in the current file…
	const sym = match (find_in_ast(ast, symbol_name, pos, uri, content, false)) {
	case let s: lsp::symbol =>
		yield s;
	case void =>
		// … second, try other files in the sam module.
		const file_path = lsp::uri_to_path(uri)?;
		yield match (find_symbol_in_same_module(file_path, symbol_name)) {
		case let s: lsp::symbol =>
			yield s;
		case void =>
			log::printfln("Symbol not found: {}", symbol_name);
			return lsp::symbol_not_found;
		case let e: lsp::error =>
			return e;
		};
	case let e: lsp::error =>
		return e;
	};
	defer free_symbol(&sym);

	return build_location_response(&sym);
};

// Handle cross-module definition lookup.
fn handle_cross_module_definition(
	ast: *hare::ast::subunit,
	module_alias: str,
	symbol_name: str,
	uri: str,
	content: []u8,
) (json::value | lsp::error) = {
	const module_path = find_import_path(ast, module_alias)?;
	defer free(module_path);

	log::printfln("Resolved module alias '{}' to path '{}'", module_alias, module_path);

	const sym = find_symbol_in_external_module(module_path, symbol_name)?;
	defer free_symbol(&sym);

	return build_location_response(&sym);
};

// Find a symbol in other files of the same module (same directory).
fn find_symbol_in_same_module(current_file: str, symbol_name: str) (lsp::symbol | void | lsp::error) = {
	let buf = match (path::init(current_file)) {
	case let b: path::buffer =>
		yield b;
	case path::error =>
		// FIXME: swallowing error.
		return void;
	};
	path::pop(&buf);
	const dir_path = path::string(&buf);

	log::printfln("Searching same module: {} for '{}'", dir_path, symbol_name);

	const harepath = match (os::getenv("HAREPATH")) {
	case let s: str =>
		yield s;
	case void =>
		yield DEFAULT_HAREPATH;
	};

	let ctx = module::context {
		harepath = harepath,
		harecache = "",
		tags = [],
	};

	const (_, srcset) = match (module::find(&ctx, &buf)) {
	case let result: (str, module::srcset) =>
		yield result;
	case module::not_found =>
		return void;
	case let e: module::error =>
		log::printfln("Module error: {}", module::strerror(e));
		return void;
	};
	defer module::finish_srcset(&srcset);

	for (let file .. srcset.ha) {
		// Skip the current file; it's been searched already.
		if (file == current_file) {
			continue;
		};

		match (find_symbol_in_module_file(file, symbol_name, false)?) {
		case let sym: lsp::symbol =>
			return sym;
		case void =>
			continue;
		};
	};

	return void;
};

// Build a location response JSON object from a symbol.
fn build_location_response(sym: *lsp::symbol) (json::value | lsp::error) = {
	let result = json::newobject();
	json::put(&result, "uri", strings::dup(sym.location.uri)?)?;

	let range_obj = json::newobject();

	let start_obj = json::newobject();
	json::put(&start_obj, "line", sym.location.range.start.line: f64)?;
	json::put(&start_obj, "character", sym.location.range.start.character: f64)?;
	json::put(&range_obj, "start", start_obj)?;

	let end_obj = json::newobject();
	json::put(&end_obj, "line", sym.location.range.end.line: f64)?;
	json::put(&end_obj, "character", sym.location.range.end.character: f64)?;
	json::put(&range_obj, "end", end_obj)?;

	json::put(&result, "range", range_obj)?;

	return result;
};
