// Copyright 2025 Hugo Osvaldo Barrera
// SPDX-License-Identifier: ISC
// Workspace and file parsing management

use bufio;
use fmt;
use fs;
use hare::ast;
use hare::lex;
use hare::module;
use hare::parse;
use hare::unparse;
use io;
use log;
use lsp;
use memio;
use os;
use strings;

// Token info for qualified identifier detection.
type token_info = struct {
	tok: lex::ltok,
	name: str,
	col_start: uint,
	col_end: uint,
};

// Convert a type to a string using unparse.
export fn type_to_string(t: *ast::_type) str = {
	// Use unparse to format the type
	let buf = memio::dynamic();
	unparse::_type(&buf, &unparse::syn_nowrap, t)!;

	// memio::string() returns a borrowed string that becomes invalid after close
	const result = strings::dup(memio::string(&buf)!)!;
	io::close(&buf)!;
	return result;
};

// Convert local file path to file:// URI
fn path_to_uri(path: str) (str | lsp::error) = {
	// Simple implementation: prepend "file://"
	// TODO: Handle relative paths, normalization, etc.
	const uri = fmt::asprintf("file://{}", path)?;
	return uri;
};

// Convert Hare lexer location to LSP position, accounting for tab expansion.
// HACK: the AST should provide enough information to resolve this.
fn hare_loc_to_lsp_pos(loc: lex::location, content: []u8) (lsp::position | lsp::error) = {
	// Line: 1-indexed in Hare → 0-indexed in LSP.
	const lsp_line: uint = if (loc.line > 0) loc.line - 1 else 0;

	const line_content = match (get_line_content(content, lsp_line)) {
	case let s: str =>
		yield s;
	case void =>
		return lsp::parse_failed;
	};
	defer free(line_content);

	// Convert lexer column (with tab expansion) to byte offset.
	const lsp_char = lex_col_to_lsp_char(line_content, loc.col);

	return lsp::position {
		line = lsp_line,
		character = lsp_char,
	};
};

// Read a specific line from file content (0-indexed line number).
export fn get_line_content(content: []u8, line_num: uint) (str | void) = {
	const text = match (strings::fromutf8(content)) {
	case let s: str =>
		yield s;
	case =>
		return void;
	};

	// TODO: maybe scan_lines is more efficient?
	const lines = match (strings::split(text, "\n")) {
	case let l: []str =>
		yield l;
	case nomem =>
		return void;
	};
	defer free(lines);

	if (line_num >= len(lines)) {
		return void;
	};

	// Return a duplicate since lines will be freed
	return match (strings::dup(lines[line_num])) {
	case let s: str =>
		yield s;
	case nomem =>
		yield void;
	};
};

// Convert Hare lexer column to LSP character position (accounting for tab expansion).
// Lexer columns are 1-indexed with tab expansion, LSP uses 0-indexed byte positions.
export fn lex_col_to_lsp_char(line_content: str, lex_col: uint) uint = {
	let current_col: uint = 1;  // Lexer columns are 1-indexed
	const bytes = strings::toutf8(line_content);

	for (let i = 0z; i < len(bytes); i += 1) {
		if (current_col >= lex_col) {
			return i: uint;
		};
		if (bytes[i] == '\t') {
			current_col = ((current_col + 7) / 8) * 8 + 1;
		} else {
			current_col += 1;
		};
	};

	// lex_col is beyond line end, return line length.
	return len(bytes): uint;
};

// Convert LSP character position to Hare lexer column (accounting for tab expansion)
// LSP uses byte positions, Hare lexer uses visual columns (tabs = 8 spaces)
fn lsp_char_to_lex_col(line_content: str, lsp_char: uint) uint = {
	let lex_col: uint = 1;  // Lexer columns are 1-indexed
	const bytes = strings::toutf8(line_content);

	for (let i = 0z; i < len(bytes) && i < lsp_char; i += 1) {
		if (bytes[i] == '\t') {
			lex_col = ((lex_col + 7) / 8) * 8 + 1;
		} else {
			lex_col += 1;
		};
	};

	return lex_col;
};

// Find the qualified identifier at a specific position in a file.
export fn find_qualified_ident_at_position(
	file_path: str,
	pos: lsp::position,
	content: []u8,
) (qualified_ident | lsp::error) = {

	// Split into lines and get target line for tab conversion.
	const lines = match (strings::split(strings::fromutf8(content)!, "\n")) {
	case let l: []str =>
		yield l;
	case nomem =>
		return lsp::parse_failed;
	};
	defer free(lines);

	if (pos.line >= len(lines)) {
		return lsp::symbol_not_found;
	};

	const hare_col = lsp_char_to_lex_col(lines[pos.line], pos.character);
	const hare_line = pos.line + 1;

	let stream = memio::fixed(content);
	let scanner = bufio::newscanner(&stream);
	defer bufio::finish(&scanner);
	let lexer = lex::init(&scanner, file_path, lex::flag::COMMENTS);

	// Collect all tokens on the target line.
	let line_tokens: []token_info = [];
	defer {
		for (let tok &.. line_tokens) {
			free(tok.name);
		};
		free(line_tokens);
	};

	for (true) {
		const tok = match (lex::lex(&lexer)) {
		case let err: lex::error =>
			return lsp::parse_failed;
		case let tok: lex::token =>
			yield tok;
		};

		if (tok.0 == lex::ltok::EOF) {
			break;
		};

		const loc = tok.2;
		if (loc.line > hare_line) {
			break;
		};

		if (loc.line == hare_line) {
			const name_str = match (tok.1) {
			case let s: str =>
				yield strings::dup(s)!;
			case =>
				yield strings::dup("")!;
			};

			// Calculate token length for end position.
			const tok_len: uint = if (tok.0 == lex::ltok::NAME) {
				yield len(name_str): uint;
			} else if (tok.0 == lex::ltok::DOUBLE_COLON) {
				yield 2;
			} else {
				yield 1;
			};

			append(line_tokens, token_info {
				tok = tok.0,
				name = name_str,
				col_start = loc.col,
				col_end = loc.col + tok_len,
			})!;
		};
	};

	// Find token behind cursor.
	let cursor_idx: (size | void) = void;
	for (let i = 0z; i < len(line_tokens); i += 1) {
		if (hare_col >= line_tokens[i].col_start && hare_col < line_tokens[i].col_end) {
			cursor_idx = i;
			break;
		};
	};

	const idx = match (cursor_idx) {
	case let i: size =>
		yield i;
	case void =>
		return lsp::symbol_not_found;
	};

	const cursor_tok = &line_tokens[idx];

	if (cursor_tok.tok != lex::ltok::NAME) {
		return lsp::symbol_not_found;
	};

	// HACK: this math probably breaks with unusual spaces.
	//       i don't think the AST gives us enough information to do better.

	// Check for qualified identifier patterns:
	// Pattern 1: MOD :: NAME (cursor on MOD -> qualifier)
	// Pattern 2: MOD :: NAME (cursor on NAME -> name)
	if (idx + 2 < len(line_tokens) &&
		line_tokens[idx + 1].tok == lex::ltok::DOUBLE_COLON &&
		line_tokens[idx + 2].tok == lex::ltok::NAME) {
		// Cursor is on the qualifier.
		return qualified_ident {
			name = strings::dup(line_tokens[idx + 2].name)!,
			qualifier = strings::dup(cursor_tok.name)!,
			cursor_on_qualifier = true,
		};
	};

	if (idx >= 2 &&
		line_tokens[idx - 1].tok == lex::ltok::DOUBLE_COLON &&
		line_tokens[idx - 2].tok == lex::ltok::NAME) {
		// Cursor is on the name, with a qualifier before.
		return qualified_ident {
			name = strings::dup(cursor_tok.name)!,
			qualifier = strings::dup(line_tokens[idx - 2].name)!,
			cursor_on_qualifier = false,
		};
	};

	return qualified_ident {
		name = strings::dup(cursor_tok.name)!,
		qualifier = void,
		cursor_on_qualifier = false,
	};
};

// Potentially qualified identifier (e.g., "fmt::println" or just "println").
export type qualified_ident = struct {
	// Symbol name (e.g., "println"). Always set.
	name: str,
	// Module qualifier if present (e.g., "fmt"), or void for local symbols.
	qualifier: (str | void),
	// True if cursor was on the qualifier part (e.g., "fmt" in "fmt::println").
	cursor_on_qualifier: bool,
};

// Free resources in a qualified_ident.
export fn free_qualified_ident(qi: *qualified_ident) void = {
	free(qi.name);
	match (qi.qualifier) {
	case let q: str =>
		free(q);
	case void =>
		void;
	};
};

// Default HAREPATH if environment variable is not set.
def DEFAULT_HAREPATH: str = "/usr/src/hare/stdlib:/usr/src/hare/third-party";

// Find module source files.
// Returns the module directory path and list of .ha source files.
// module_path is e.g. "fmt" or "math::random".
fn find_module_sources(module_path: str) ((str, []str) | lsp::error) = {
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

	let ident: ast::ident = [];
	let tok = strings::tokenize(module_path, "::");
	for (let part => strings::next_token(&tok)) {
		append(ident, part)!;
	};
	defer free(ident);

	const (path, srcset) = match (module::find(&ctx, ident)) {
	case let result: (str, module::srcset) =>
		yield result;
	case module::not_found =>
		return lsp::symbol_not_found;
	case let e: module::error =>
		log::printfln("Module error: {}", module::strerror(e));
		return lsp::symbol_not_found;
	};

	// Duplicate path: it's statically allocated by module::find.
	const path_dup = strings::dup(path)!;

	// Duplicate the strings since srcset will be freed.
	let files: []str = alloc([], len(srcset.ha))!;
	for (let file .. srcset.ha) {
		append(files, strings::dup(file)!)!;
	};

	module::finish_srcset(&srcset);

	return (path_dup, files);
};

// Find a symbol in an external module by parsing module files and using AST walking.
export fn find_symbol_in_external_module(module_path: str, symbol_name: str) (lsp::symbol | lsp::error) = {
	const (dir_path, files) = find_module_sources(module_path)?;
	defer free(dir_path);
	defer strings::freeall(files);

	for (let file .. files) {
		match (find_symbol_in_module_file(file, symbol_name, true)?) {
		case let sym: lsp::symbol =>
			return sym;
		case void =>
			continue;  // Try next file.
		};
	};

	return lsp::symbol_not_found;
};

// Parse a module file and search for a symbol by name.
fn find_symbol_in_module_file(file_path: str, symbol_name: str, exported_only: bool) (lsp::symbol | void | lsp::error) = {
	const file = match (os::open(file_path)) {
	case let f: io::file =>
		yield f;
	case let err: fs::error =>
		return lsp::parse_failed;
	};
	defer io::close(file)!;

	const content = match (io::drain(file)) {
	case let bytes: []u8 =>
		yield bytes;
	case let err: io::error =>
		return lsp::parse_failed;
	};
	defer free(content);

	let stream = memio::fixed(content);
	let scanner = bufio::newscanner(&stream);
	defer bufio::finish(&scanner);

	let lexer = lex::init(&scanner, file_path, lex::flag::COMMENTS);

	const subunit = match (parse::subunit(&lexer)) {
	case let su: ast::subunit =>
		yield su;
	case let err: parse::error =>
		return lsp::parse_failed;
	};
	defer ast::subunit_finish(subunit);

	const uri = path_to_uri(file_path)?;
	defer free(uri);

	return match (find_in_ast(&subunit, symbol_name, void, uri, content, exported_only)) {
	case let s: lsp::symbol =>
		yield s;
	case void =>
		yield void;
	case let e: lsp::error =>
		yield e;
	};
};

// Find the full module path for an import alias by walking the AST.
fn find_import_path(ast: *ast::subunit, alias: str) (str | lsp::error) = {
	for (let imp &.. ast.imports) {
		// Get the module name (last component of ident).
		const name = if (len(imp.ident) > 0) {
			yield imp.ident[len(imp.ident) - 1];
		} else {
			continue;
		};

		const display_name: str = match (imp.bindings) {
		case let a: ast::import_alias =>
			yield a: str;
		case =>
			yield name;
		};

		if (display_name == alias) {
			let path_buf = memio::dynamic();
			let first = true;
			for (let ident .. imp.ident) {
				if (!first) {
					memio::concat(&path_buf, "::")!;
				};
				first = false;
				memio::concat(&path_buf, ident)!;
			};
			return memio::string(&path_buf)!;
		};
	};
	log::printfln("Import alias '{}' not found in AST", alias);
	return lsp::symbol_not_found;
};
