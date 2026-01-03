// Copyright 2025 Hugo Osvaldo Barrera
// SPDX-License-Identifier: ISC
// Tests using sample files to verify symbol resolution via AST walking.

use encoding::json;
use fmt;
use hare::ast;
use io;
use lsp;
use os;
use strings;

// Helper to read file content for tests.
fn read_file_content(file_path: str) []u8 = {
	const file = os::open(file_path)!;
	defer io::close(file)!;
	return io::drain(file)!;
};

// Get the AST for a document by file path.
fn get_ast(cache: *document_cache, path: str) (*ast::subunit | lsp::error) = {
	const uri = fmt::asprintf("file://{}", path)?;
	defer free(uri);
	return get_ast_by_uri(cache, uri);
};

// Get the content for a document by file path.
fn get_content(cache: *document_cache, path: str) ([]u8 | lsp::error) = {
	const uri = fmt::asprintf("file://{}", path)?;
	defer free(uri);
	return get_content_by_uri(cache, uri);
};

// Test finding a local variable at a specific position
@test fn test_find_local_variable() void = {
	const file_path = "samples/simple.ha";
	const content = read_file_content(file_path);
	defer free(content);

	// Line 11 (0-indexed) should be: "	const greeting = fmt::asprintf(...);"
	// Look for "greeting" at position around character 8.
	const pos = lsp::position {
		line = 11,
		character = 8,
	};

	const qi = find_qualified_ident_at_position(file_path, pos, content)!;
	defer free_qualified_ident(&qi);

	fmt::errorfln("Found identifier at simple.ha:11:8 = '{}'", qi.name)!;
	assert(qi.name == "greeting", "Expected to find 'greeting'");
};

// Test "go to definition" on a local variable definition itself
@test fn test_definition_on_definition() void = {
	const file_path = "samples/simple.ha";
	const uri = fmt::asprintf("file://{}", file_path)!;
	defer free(uri);

	// Line 11 (0-indexed): "	const greeting = fmt::asprintf(...);".
	// Cursor at character 8 is ON the definition of 'greeting'.
	const def_pos = lsp::position {
		line = 11,
		character = 8,
	};

	let cache: document_cache = [];
	defer free_cache(&cache);

	const content = read_file_content(file_path);
	add_document(&cache, uri, content)!;

	const ast = get_ast(&cache, file_path)!;
	const cached_content = get_content(&cache, file_path)!;

	const qi = find_qualified_ident_at_position(file_path, def_pos, cached_content)!;
	defer free_qualified_ident(&qi);

	assert(qi.name == "greeting", "Should find 'greeting' at position");

	const sym = match (find_in_ast(ast, qi.name, def_pos, uri, cached_content, false)) {
	case let s: lsp::symbol =>
		yield s;
	case void =>
		abort("go-to-definition should work on the definition itself");
	case lsp::error =>
		abort("find_in_ast returned error");
	};
	defer free_symbol(&sym);

	assert(sym.location.range.start.line == 11, "greeting should be on line 11");
	assert(
		sym.location.range.start.character == 18,
		"greeting binding should point to initializer position"
	);

	// Looking up 'greeting' from a usage position should return the same definition.
	const usage_pos = lsp::position {
		line = 12,  // "defer free(greeting);"
		character = 13,  // Somewhere in 'greeting'
	};

	const found_sym = match (find_in_ast(ast, qi.name, usage_pos, uri, cached_content, false)) {
	case let s: lsp::symbol =>
		yield s;
	case void =>
		abort("Should find greeting symbol from usage position");
	case lsp::error =>
		abort("find_in_ast returned error");
	};
	defer free_symbol(&found_sym);

	assert(found_sym.location.range.start.line == 11, "Found symbol should point to line 11");
	assert(
		found_sym.location.range.start.character == 18,
		"Found symbol should point to initializer position"
	);
};

// Test finding a function parameter.
@test fn test_find_parameter() void = {
	const file_path = "samples/simple.ha";
	const content = read_file_content(file_path);
	defer free(content);

	// Line 10 (0-indexed) should be: "export fn greet(name: str, count: int) void = {"
	// Let's find "name" parameter at position around character 17
	const pos = lsp::position {
		line = 10,
		character = 17,
	};

	const qi = find_qualified_ident_at_position(file_path, pos, content)!;
	defer free_qualified_ident(&qi);

	fmt::errorfln("Found identifier at simple.ha:10:17 = '{}'", qi.name)!;
	assert(qi.name == "name", "Expected to find parameter 'name'");
};

// Test finding a variable in nested scope.
@test fn test_find_nested_variable() void = {
	const file_path = "samples/simple.ha";
	const content = read_file_content(file_path);
	defer free(content);

	// Line 25 (0-indexed) should be inside the if block: "		const msg = ...".
	// Find "msg"
	const pos = lsp::position {
		line = 25,
		character = 9,
	};

	const qi = find_qualified_ident_at_position(file_path, pos, content)!;
	defer free_qualified_ident(&qi);

	fmt::errorfln("Found identifier at simple.ha:25:9 = '{}'", qi.name)!;
	assert(qi.name == "msg", "Expected to find 'msg'");
};

// Test go-to-definition for module names (e.g., fmt in fmt::println).
@test fn test_goto_module_name() void = {
	const file_path = "samples/imports.ha";
	const uri = fmt::asprintf("file://{}", file_path)!;
	defer free(uri);

	let cache: document_cache = [];
	defer free_cache(&cache);

	const content = read_file_content(file_path);
	add_document(&cache, uri, content)!;

	const ast = get_ast(&cache, file_path)!;
	const cached_content = get_content(&cache, file_path)!;

	// Cursor on "fmt" should navigate to "use fmt;".
	// Line 7 (0-indexed line 6): "	fmt::println(...);"
	// Character 1 is on 'f' of fmt (after the tab).
	const pos = lsp::position {
		line = 6,
		character = 1,
	};

	const qi = find_qualified_ident_at_position(file_path, pos, cached_content)!;
	defer free_qualified_ident(&qi);

	fmt::errorfln("Found identifier at imports.ha:7:1 = '{}'", qi.name)!;
	// When cursor is on "fmt", the new API returns the qualifier in the result.
	match (qi.qualifier) {
	case let q: str =>
		assert(q == "fmt", "Expected qualifier to be 'fmt'");
	case void =>
		abort("Expected qualifier to be set when cursor is on fmt");
	};
	assert(qi.cursor_on_qualifier, "cursor_on_qualifier should be true");

	const sym = match (find_in_ast(ast, "fmt", pos, uri, cached_content, false)) {
	case let s: lsp::symbol =>
		yield s;
	case void =>
		abort("Should find 'fmt' symbol for import via AST walker");
	case lsp::error =>
		abort("find_in_ast returned error");
	};
	defer free_symbol(&sym);

	// Line 2 (0-indexed line 1) is "use fmt;" in samples/imports.ha.
	assert(sym.location.range.start.line == 1, "Should point to use statement");
};

// Test go-to-definition for qualified module names (e.g., random from use math::random).
@test fn test_goto_qualified_module_name() void = {
	const file_path = "samples/imports.ha";
	const uri = fmt::asprintf("file://{}", file_path)!;
	defer free(uri);

	let cache: document_cache = [];
	defer free_cache(&cache);

	const content = read_file_content(file_path);
	add_document(&cache, uri, content)!;

	const ast = get_ast(&cache, file_path)!;
	const cached_content = get_content(&cache, file_path)!;

	// Look for "random" import - from "use math::random;".
	// We use hover info to check that it's a MODULE with the right type_info.
	const pos = lsp::position {
		line = 2,  // Line 3 (0-indexed line 2) is "use math::random;"
		character = 10,  // On "random"
	};

	const sym = match (find_in_ast(ast, "random", pos, uri, cached_content, false)) {
	case let s: lsp::symbol =>
		yield s;
	case void =>
		abort("Should find 'random' as an import via AST walker");
	case lsp::error =>
		abort("find_in_ast returned error");
	};
	defer free_symbol(&sym);

	assert(sym.kind == lsp::symbol_kind::MODULE, "random should be a MODULE symbol");
	assert(sym.type_info == "math::random", "random type_info should be 'math::random'");
	// Line 3 (0-indexed line 2) is "use math::random;" in samples/imports.ha.
	assert(sym.location.range.start.line == 2, "random import should be on line 2");
};

// Test finding qualified identifiers (e.g., fmt::println) - cursor on println.
@test fn test_find_qualified_ident_println() void = {
	const file_path = "samples/imports.ha";
	const content = read_file_content(file_path);
	defer free(content);

	// Line 7 (0-indexed 6): "\tfmt::println("Testing imports")!;"
	// Test cursor on "println" (character ~6 after tab).
	const pos = lsp::position {
		line = 6,
		character = 6,  // Points to 'p' in println.
	};

	const qi = find_qualified_ident_at_position(file_path, pos, content)!;
	defer free_qualified_ident(&qi);

	assert(qi.name == "println", "Expected name to be 'println'");
	match (qi.qualifier) {
	case let q: str =>
		assert(q == "fmt", "Expected qualifier to be 'fmt'");
	case void =>
		abort("Expected qualifier to be set");
	};
	// Cursor on "println" should NOT be marked as cursor_on_qualifier.
	assert(!qi.cursor_on_qualifier, "cursor_on_qualifier should be false for 'println'");
};

// Test that cursor on module qualifier detects cursor_on_qualifier.
@test fn test_cursor_on_qualifier_fmt() void = {
	const file_path = "samples/imports.ha";
	const content = read_file_content(file_path);
	defer free(content);

	// Line 7 (0-indexed 6): "\tfmt::println("Testing imports")!;"
	// Cursor on "fmt" (character 1 after tab).
	const pos = lsp::position {
		line = 6,
		character = 1,  // Points to 'f' in fmt.
	};

	const qi = find_qualified_ident_at_position(file_path, pos, content)!;
	defer free_qualified_ident(&qi);

	// When cursor is on "fmt", the name is "println" but cursor_on_qualifier is true.
	assert(qi.name == "println", "Expected name to be 'println'");
	match (qi.qualifier) {
	case let q: str =>
		assert(q == "fmt", "Expected qualifier to be 'fmt'");
	case void =>
		abort("Expected qualifier to be set");
	};
	// Cursor is on "fmt", so cursor_on_qualifier should be true.
	assert(qi.cursor_on_qualifier, "cursor_on_qualifier should be true for cursor on 'fmt'");
};

// Test finding unqualified identifiers.
@test fn test_find_qualified_ident_local() void = {
	const file_path = "samples/simple.ha";
	const content = read_file_content(file_path);
	defer free(content);

	// Line 16 (0-indexed 15): "\tfor (i < count; i += 1) {"
	// Test cursor on "i" (character 6 after tab).
	const pos = lsp::position {
		line = 15,
		character = 6,
	};

	const qi = find_qualified_ident_at_position(file_path, pos, content)!;
	defer free_qualified_ident(&qi);

	fmt::errorfln(
		"Found ident: name='{}', qualifier={}",
		qi.name,
		match (qi.qualifier) {
		case let q: str => yield q;
		case void => yield "<void>";
	})!;

	assert(qi.name == "i", "Expected name to be 'i'");
	match (qi.qualifier) {
	case void =>
		void;
	case let q: str =>
		abort("Expected no qualifier for local variable");
	};
};

// Test module source finding via hare::module.
@test fn test_find_fmt_module_sources() void = {
	// Find the "fmt" module sources.
	const (path, files) = find_module_sources("fmt")!;
	defer free(path);
	defer strings::freeall(files);

	fmt::errorfln("Found fmt module at: {} ({} files)", path, len(files))!;
	assert(strings::hassuffix(path, "/fmt"), "Expected path to end with /fmt");
	assert(len(files) > 0, "Expected at least one .ha file in fmt module");
};

// Test finding a symbol in an external module.
@test fn test_find_fmt_println() void = {
	const sym = find_symbol_in_external_module("fmt", "println")!;
	defer free_symbol(&sym);

	fmt::errorfln("Found println in fmt: {}", sym.type_info)!;
	assert(sym.name == "println", "Expected to find 'println'");
	assert(sym.kind == lsp::symbol_kind::FUNCTION, "println should be a function");
};

// Test cross-module go-to-definition (fmt::println).
@test fn test_cross_module_definition() void = {
	const file_path = "samples/imports.ha";
	const content = read_file_content(file_path);
	defer free(content);

	// Line 7 (0-indexed 6): "\tfmt::println("Testing imports")!;"
	// Cursor on "println".
	const pos = lsp::position {
		line = 6,
		character = 6,
	};

	const qi = find_qualified_ident_at_position(file_path, pos, content)!;
	defer free_qualified_ident(&qi);

	assert(qi.name == "println", "Expected name to be 'println'");
	const qualifier = match (qi.qualifier) {
	case let q: str =>
		yield q;
	case void =>
		abort("Expected qualifier to be set");
	};
	assert(qualifier == "fmt", "Expected qualifier to be 'fmt'");

	// Find the symbol in the external module.
	const sym = find_symbol_in_external_module(qualifier, "println")!;
	defer free_symbol(&sym);

	const loc = sym.location;

	fmt::errorfln("Cross-module definition: println is at {}:{}",
		loc.uri, loc.range.start.line)!;

	assert(
		strings::hassuffix(loc.uri, "/fmt/print.ha") ||
		strings::hassuffix(loc.uri, "/fmt/wrappers.ha"),
		"println should be defined in fmt/print.ha or fmt/wrappers.ha"
	);
};

// Test go-to-definition for forward reference (function call above its declaration).
@test fn test_forward_reference_definition() void = {
	const file_path = "samples/forward_ref.ha";
	const uri = fmt::asprintf("file://{}", file_path)!;
	defer free(uri);

	let cache: document_cache = [];
	defer free_cache(&cache);

	const content = read_file_content(file_path);
	add_document(&cache, uri, content)!;

	const ast = get_ast(&cache, file_path)!;
	const cached_content = get_content(&cache, file_path)!;

	// Line 5 (0-indexed): "	const result = helper(42);"
	// "helper" should resolve to the function on line 10
	const pos = lsp::position {
		line = 5,
		character = 17,
	};

	const sym = match (find_in_ast(ast, "helper", pos, uri, cached_content, false)) {
	case let s: lsp::symbol =>
		yield s;
	case void =>
		abort("Should find 'helper' function via forward reference");
	case lsp::error =>
		abort("find_in_ast returned error");
	};
	defer free_symbol(&sym);

	// helper is declared on line 10 (0-indexed)
	assert(sym.location.range.start.line == 10, "helper should be on line 10");
	assert(sym.kind == lsp::symbol_kind::FUNCTION, "helper should be a function");
};

// Test go-to-definition for a symbol defined in another file of the same module.
@test fn test_cross_file_same_module() void = {
	const file_path = "samples/multifile/main.ha";
	const uri = fmt::asprintf("file://{}", file_path)!;
	defer free(uri);

	let cache: document_cache = [];
	defer free_cache(&cache);

	const content = read_file_content(file_path);
	add_document(&cache, uri, content)!;

	// Line 4 (0-indexed): "	const result = helper_function();"
	// "helper_function" is defined in helper.ha, not main.ha.
	const params = lsp::text_document_position_params {
		text_document = lsp::text_document_identifier {
			uri = uri,
		},
		position = lsp::position {
			line = 4,
			character = 17,
		},
	};

	match (handle_definition(&cache, params)) {
	case let result: json::value =>
		defer json::finish(result);
		const result_str = json::dumpstr(result);
		defer free(result_str);
		fmt::errorfln("Cross-file definition result: {}", result_str)!;

		assert(
			strings::contains(result_str, "helper.ha"),
			"Should find helper_function in helper.ha"
		);
	case let e: lsp::error =>
		fmt::errorfln("Error: {}", lsp::strerror(e))!;
		abort("Should find helper_function in helper.ha");
	};
};

// Test go-to-definition for tuple unpacking (let (x, y) = ...).
@test fn test_tuple_unpack_definition() void = {
	const file_path = "samples/tuple_unpack.ha";
	const uri = fmt::asprintf("file://{}", file_path)!;
	defer free(uri);

	let cache: document_cache = [];
	defer free_cache(&cache);

	const content = read_file_content(file_path);
	add_document(&cache, uri, content)!;

	const ast = get_ast(&cache, file_path)!;
	const cached_content = get_content(&cache, file_path)!;

	// Line 12 (0-indexed 11): "	let (x, y) = get_coords();"
	// Line 13 (0-indexed 12): "	fmt::printfln("x={}, y={}", x, y)!;"
	// Look up 'x' from line 13.
	const pos = lsp::position {
		line = 12,
		character = 29,  // Position of 'x' in the printfln call.
	};

	const sym = match (find_in_ast(ast, "x", pos, uri, cached_content, false)) {
	case let s: lsp::symbol =>
		yield s;
	case void =>
		abort("Should find 'x' from tuple unpacking");
	case lsp::error =>
		abort("find_in_ast returned error");
	};
	defer free_symbol(&sym);

	fmt::errorfln("Found tuple unpack symbol: name={}, type={}, line={}",
		sym.name, sym.type_info, sym.location.range.start.line)!;

	assert(sym.name == "x", "Symbol name should be 'x'");
	// Line 11 (0-indexed) has the unpacking binding.
	assert(sym.location.range.start.line == 11, "x should be defined on line 11");
	assert(sym.kind == lsp::symbol_kind::VARIABLE, "x should be a variable");
};

// Test go-to-definition for second element in tuple unpacking.
@test fn test_tuple_unpack_second_element() void = {
	const file_path = "samples/tuple_unpack.ha";
	const uri = fmt::asprintf("file://{}", file_path)!;
	defer free(uri);

	let cache: document_cache = [];
	defer free_cache(&cache);

	const content = read_file_content(file_path);
	add_document(&cache, uri, content)!;

	const ast = get_ast(&cache, file_path)!;
	const cached_content = get_content(&cache, file_path)!;

	// Look up 'y' from line 13 (0-indexed 12).
	const pos = lsp::position {
		line = 12,
		character = 32,  // Position of 'y' in the printfln call.
	};

	const sym = match (find_in_ast(ast, "y", pos, uri, cached_content, false)) {
	case let s: lsp::symbol =>
		yield s;
	case void =>
		abort("Should find 'y' from tuple unpacking");
	case lsp::error =>
		abort("find_in_ast returned error");
	};
	defer free_symbol(&sym);

	assert(sym.name == "y", "Symbol name should be 'y'");
	assert(sym.location.range.start.line == 11, "y should be defined on line 11");
};

// Test go-to-definition for match case binding (case let n: int =>).
@test fn test_match_case_binding() void = {
	const file_path = "samples/simple.ha";
	const uri = fmt::asprintf("file://{}", file_path)!;
	defer free(uri);

	let cache: document_cache = [];
	defer free_cache(&cache);

	const content = read_file_content(file_path);
	add_document(&cache, uri, content)!;

	const ast = get_ast(&cache, file_path)!;
	const cached_content = get_content(&cache, file_path)!;

	// simple.ha has:
	// Line 36 (0-indexed 35): "	case let n: int =>"
	// Line 37 (0-indexed 36): "		fmt::printfln("Got number: {}", n)!;"
	// Look up 'n' from line 37.
	const pos = lsp::position {
		line = 36,
		character = 35,  // Position of 'n' in the printfln call.
	};

	const sym = match (find_in_ast(ast, "n", pos, uri, cached_content, false)) {
	case let s: lsp::symbol =>
		yield s;
	case void =>
		abort("Should find 'n' from match case binding");
	case lsp::error =>
		abort("find_in_ast returned error");
	};
	defer free_symbol(&sym);

	fmt::errorfln("Found match case symbol: name={}, type={}, line={}",
		sym.name, sym.type_info, sym.location.range.start.line)!;

	assert(sym.name == "n", "Symbol name should be 'n'");
	// Line 35 (0-indexed) has "case let n: int =>"
	assert(sym.location.range.start.line == 35, "n should be defined on line 35");
	assert(sym.kind == lsp::symbol_kind::VARIABLE, "n should be a variable");
	assert(sym.type_info == "int", "n should have type 'int'");
};

// Test go-to-definition for second match case binding (case let s: str =>).
@test fn test_match_case_binding_str() void = {
	const file_path = "samples/simple.ha";
	const uri = fmt::asprintf("file://{}", file_path)!;
	defer free(uri);

	let cache: document_cache = [];
	defer free_cache(&cache);

	const content = read_file_content(file_path);
	add_document(&cache, uri, content)!;

	const ast = get_ast(&cache, file_path)!;
	const cached_content = get_content(&cache, file_path)!;

	// simple.ha has:
	// Line 38 (0-indexed 37): "	case let s: str =>"
	// Line 39 (0-indexed 38): "		fmt::printfln("Got string: {}", s)!;"
	// Look up 's' from line 39.
	const pos = lsp::position {
		line = 38,
		character = 35,  // Position of 's' in the printfln call.
	};

	const sym = match (find_in_ast(ast, "s", pos, uri, cached_content, false)) {
	case let s: lsp::symbol =>
		yield s;
	case void =>
		abort("Should find 's' from match case binding");
	case lsp::error =>
		abort("find_in_ast returned error");
	};
	defer free_symbol(&sym);

	assert(sym.name == "s", "Symbol name should be 's'");
	// Line 37 (0-indexed) has "case let s: str =>"
	assert(sym.location.range.start.line == 37, "s should be defined on line 37");
	assert(sym.type_info == "str", "s should have type 'str'");
};

// Test documentSymbol returns symbols.
@test fn test_document_symbol() void = {
	const file_path = "samples/simple.ha";
	const uri = fmt::asprintf("file://{}", file_path)!;
	defer free(uri);

	let cache: document_cache = [];
	defer free_cache(&cache);

	const content = read_file_content(file_path);
	add_document(&cache, uri, content)!;

	const result = match (handle_document_symbol(&cache, uri)) {
	case let r: json::value =>
		yield r;
	case let e: lsp::error =>
		fmt::errorfln("Error: {}", lsp::strerror(e))!;
		abort("handle_document_symbol should not return error");
	};
	defer json::finish(result);

	// Result must be an array.
	assert(result is []json::value, "Result should be an array");
	const symbols = result as []json::value;

	fmt::errorfln("Document symbols found: {}", len(symbols))!;

	assert(len(symbols) >= 5, "Expected at least 5 symbols");

	let found_fmt = false;
	let found_message = false;
	let found_counter = false;
	let found_greet = false;
	let found_process_data = false;
	for (let sym .. symbols) {
		if (!(sym is json::object)) {
			continue;
		};
		let obj = sym as json::object;
		const name_val = json::get(&obj, "name");
		if (name_val is void) {
			continue;
		};
		const name_ptr = name_val as *json::value;
		if (!(*name_ptr is str)) {
			continue;
		};
		const name = *name_ptr as str;

		if (name == "fmt") found_fmt = true;
		if (name == "MESSAGE") found_message = true;
		if (name == "counter") found_counter = true;
		if (name == "greet") found_greet = true;
		if (name == "process_data") found_process_data = true;
	};

	assert(found_fmt, "Should find 'fmt' import");
	assert(found_message, "Should find 'MESSAGE' constant");
	assert(found_counter, "Should find 'counter' global");
	assert(found_greet, "Should find 'greet' function");
	assert(found_process_data, "Should find 'process_data' function");

	let greet_children = 0z;
	for (let sym .. symbols) {
		if (!(sym is json::object)) {
			continue;
		};
		let obj = sym as json::object;
		const name_val = json::get(&obj, "name");
		if (name_val is void) {
			continue;
		};
		const name_ptr = name_val as *json::value;
		if (!(*name_ptr is str)) {
			continue;
		};
		const name = *name_ptr as str;

		if (name == "greet") {
			const children_val = json::get(&obj, "children");
			if (children_val is void) {
				continue;
			};
			const children_ptr = children_val as *json::value;
			if (*children_ptr is []json::value) {
				greet_children = len(*children_ptr as []json::value);
			};
		};
	};

	fmt::errorfln("greet() has {} children", greet_children)!;
	assert(greet_children >= 4, "greet() should have at least 4 children (params + locals)");
};
