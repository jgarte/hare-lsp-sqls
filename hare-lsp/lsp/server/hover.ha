// Copyright 2025 Hugo Osvaldo Barrera
// SPDX-License-Identifier: ISC
// "Hover info" feature implementation

use encoding::json;
use fmt;
use hare::ast;
use log;
use lsp;
use memio;
use strings;

// Returns hover information for a symbol at a position.
export fn handle_hover(cache: *document_cache, params: lsp::text_document_position_params) (json::value | lsp::error) = {
	log::printfln("Hover request for {}:{}:{}",
		params.text_document.uri, params.position.line, params.position.character);

	const uri = params.text_document.uri;
	const file_path = lsp::uri_to_path(uri)?;

	const ast = get_ast_by_uri(cache, uri)?;
	const content = get_content_by_uri(cache, uri)?;

	const qi = find_qualified_ident_at_position(file_path, params.position, content)?;
	defer free_qualified_ident(&qi);

	return handle_qualified_hover(ast, &qi, params.position, uri, content);
};

// Handle hover lookup for qualified identifiers (e.g., fmt::println).
fn handle_qualified_hover(
	ast: *ast::subunit,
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
		return handle_cross_module_hover(ast, module_alias, qi.name);
	case void =>
		// Unqualified identifier.
		yield qi.name;
	};

	let sym = match (find_in_ast(ast, symbol_name, pos, uri, content, false)) {
	case let s: lsp::symbol =>
		yield s;
	case void =>
		log::printfln("Symbol not found: {}", symbol_name);
		return lsp::symbol_not_found;
	case let e: lsp::error =>
		return e;
	};
	defer free_symbol(&sym);

	return build_hover_response(&sym, void);
};

// Handle cross-module hover lookup.
fn handle_cross_module_hover(
	ast: *ast::subunit,
	module_alias: str,
	symbol_name: str,
) (json::value | lsp::error) = {
	const module_path = find_import_path(ast, module_alias)?;
	defer free(module_path);

	log::printfln("Resolved module alias '{}' to path '{}'", module_alias, module_path);

	const sym = find_symbol_in_external_module(module_path, symbol_name)?;
	defer free_symbol(&sym);

	log::printfln("Found {} in module {}: {}", symbol_name, module_path, sym.type_info);

	return build_hover_response(&sym, module_alias);
};

// Build a hover response JSON object from a symbol.
fn build_hover_response(sym: *lsp::symbol, module_name: (str | void)) (json::value | lsp::error) = {
	log::printfln("Found symbol: {} ({})", sym.name, sym.type_info);

	const kind_str = lsp::symbol_kind_to_string(sym.kind);

	// Build qualified name (e.g., "fmt::println" or just "println").
	const qualified_name: str = match (module_name) {
	case let m: str =>
		yield fmt::asprintf("{}::{}", m, sym.name)?;
	case void =>
		yield strings::dup(sym.name)?;
	};
	defer free(qualified_name);

	const markdown: str = if (len(sym.docs) > 0) {
		yield fmt::asprintf(
			"**{}**\n\n```hare\n{}\n```\n\n{}\n\n*{}*",
			qualified_name, sym.type_info, sym.docs, kind_str
		)?;
	} else {
		yield fmt::asprintf(
			"**{}**\n\n```hare\n{}\n```\n\n*{}*",
			qualified_name, sym.type_info, kind_str
		)?;
	};
	defer free(markdown);

	let result = json::newobject();

	let contents_obj = json::newobject();
	json::put(&contents_obj, "kind", strings::dup("markdown")?)?;
	json::put(&contents_obj, "value", strings::dup(markdown)?)?;
	json::put(&result, "contents", contents_obj)?;

	return result;
};
