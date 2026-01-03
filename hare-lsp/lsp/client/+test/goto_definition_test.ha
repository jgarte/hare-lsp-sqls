// Copyright 2025 Hugo Osvaldo Barrera
// SPDX-License-Identifier: ISC
// Integration tests for go-to-definition using sample files

use encoding::json;
use errors;
use fmt;
use io;
use os;
use os::exec;
use strings;
use time;

// Helper to get test socket path
fn get_test_socket() str = {
	return "/tmp/test-hare-lsp.sock";
};

// Helper to read file content as string.
fn read_file_content(file_path: str) str = {
	const file = os::open(file_path)!;
	defer io::close(file)!;
	const bytes = io::drain(file)!;
	defer free(bytes);
	return strings::dup(strings::fromutf8(bytes)!)!;
};

// Server process handle.
let server_proc: (exec::process | void) = void;
let server_started: bool = false;

// Start the LSP server if not already running.
fn ensure_server() void = {
	if (server_started) {
		return;
	};

	const socket_path = get_test_socket();

	os::remove(socket_path): void;

	let cmd = match (exec::cmd("./hare-lsp", "-s", socket_path)) {
	case let c: exec::command =>
		yield c;
	case =>
		fmt::fatal("Failed to create server command");
	};

	server_proc = match (exec::start(&cmd)) {
	case let p: exec::process =>
		yield p;
	case =>
		fmt::fatal("Failed to start server");
	};

	server_started = true;

	time::sleep(100 * time::MILLISECOND);
};

// Stop the server.
fn stop_server() void = {
	match (server_proc) {
	case let p: exec::process =>
		exec::kill(p): void;
		exec::wait(&p): void;
		server_proc = void;
	case void =>
		void;
	};
	server_started = false;

	os::remove(get_test_socket()): void;
};

// Cleanup after all tests.
@fini fn cleanup() void = {
	stop_server();
};

// Helper to convert file path to URI.
fn path_to_uri(path: str) str = {
	return fmt::asprintf("file://{}", path)!;
};

// Helper to extract position from JSON location response.
type test_position = struct {
	line: uint,
	character: uint,
};

type test_location = struct {
	uri: str,
	start: test_position,
	end: test_position,
};

fn parse_location(result: json::value) (test_location | void) = {
	const obj = match (result) {
	case let o: json::object => yield o;
	case => return;
	};

	const uri_ptr = match (json::get(&obj, "uri")) {
	case void => return;
	case let v: *json::value => yield v;
	};
	const uri = match (*uri_ptr) {
	case let s: str => yield strings::dup(s)!;
	case => return;
	};

	const range_ptr = match (json::get(&obj, "range")) {
	case void => return;
	case let v: *json::value => yield v;
	};
	const range_obj = match (*range_ptr) {
	case let o: json::object => yield o;
	case => return;
	};

	const start_ptr = match (json::get(&range_obj, "start")) {
	case void => return;
	case let v: *json::value => yield v;
	};
	const start_obj = match (*start_ptr) {
	case let o: json::object => yield o;
	case => return;
	};

	const start_line_ptr = match (json::get(&start_obj, "line")) {
	case void => return;
	case let v: *json::value => yield v;
	};
	const start_line: uint = match (*start_line_ptr) {
	case let n: f64 => yield n: uint;
	case => return;
	};

	const start_char_ptr = match (json::get(&start_obj, "character")) {
	case void => return;
	case let v: *json::value => yield v;
	};
	const start_char: uint = match (*start_char_ptr) {
	case let n: f64 => yield n: uint;
	case => return;
	};

	const end_ptr = match (json::get(&range_obj, "end")) {
	case void => return;
	case let v: *json::value => yield v;
	};
	const end_obj = match (*end_ptr) {
	case let o: json::object => yield o;
	case => return;
	};

	const end_line_ptr = match (json::get(&end_obj, "line")) {
	case void => return;
	case let v: *json::value => yield v;
	};
	const end_line: uint = match (*end_line_ptr) {
	case let n: f64 => yield n: uint;
	case => return;
	};

	const end_char_ptr = match (json::get(&end_obj, "character")) {
	case void => return;
	case let v: *json::value => yield v;
	};
	const end_char: uint = match (*end_char_ptr) {
	case let n: f64 => yield n: uint;
	case => return;
	};

	return test_location {
		uri = uri,
		start = test_position { line = start_line, character = start_char },
		end = test_position { line = end_line, character = end_char },
	};
};

fn free_test_location(loc: *test_location) void = {
	free(loc.uri);
};

// Test go-to-definition on a local variable
@test fn test_goto_local_variable() void = {
	ensure_server();
	defer stop_server();
	const socket_path = get_test_socket();
	const c = connect(socket_path)!;
	defer close(&c);

	const init_resp = send_initialize(&c)!;
	defer json::finish(init_resp);
	send_initialized(&c)!;

	const file_path = "samples/simple.ha";
	const uri = path_to_uri(file_path);
	defer free(uri);

	const content = read_file_content(file_path);
	defer free(content);
	send_did_open(&c, uri, content)!;

	// Line 12 (0-indexed): "	defer free(greeting);"
	// 'greeting' here should point to line 11 where it's defined.
	const resp = send_definition(&c, uri, 12, 14)!;
	defer json::finish(resp);

	const loc = match (parse_location(resp)) {
	case let l: test_location => yield l;
	case void => abort("Failed to parse location");
	};
	defer free_test_location(&loc);

	fmt::printfln(
		"Go-to-definition from usage (12:14) -> definition at {}:{}",
		loc.start.line, loc.start.character
	)!;

	// Should point to line 11 (0-indexed) where 'greeting' is defined
	// Line 11: "	const greeting = fmt::asprintf(...);"
	assert(loc.start.line == 11, "Should point to line 11 where greeting is defined");
};

// Test go-to-definition on a function parameter
@test fn test_goto_parameter() void = {
	ensure_server();
	defer stop_server();
	const socket_path = get_test_socket();
	const c = connect(socket_path)!;
	defer close(&c);

	const init_resp = send_initialize(&c)!;
	defer json::finish(init_resp);
	send_initialized(&c)!;

	const file_path = "samples/simple.ha";
	const uri = path_to_uri(file_path);
	defer free(uri);

	const content = read_file_content(file_path);
	defer free(content);
	send_did_open(&c, uri, content)!;

	// Line 11 (0-indexed): "	const greeting = fmt::asprintf("Hello, {}!", name)!;"
	// Position 46 is 'n' in 'name' (the parameter reference)
	// Should point to the parameter declaration on line 10.
	const resp = send_definition(&c, uri, 11, 46)!;
	defer json::finish(resp);

	const loc = match (parse_location(resp)) {
	case let l: test_location => yield l;
	case void => abort("Failed to parse location");
	};
	defer free_test_location(&loc);

	fmt::printfln(
		"Go-to-definition from param usage (11:46) -> param def at {}:{}",
		loc.start.line, loc.start.character
	)!;

	// Should point to line 10 where the parameter is defined.
	// Line 10: "export fn greet(name: str, count: int) void = {"
	assert(loc.start.line == 10, "Should point to line 10 where name parameter is defined");
};

// Test go-to-definition when cursor is ON the definition
@test fn test_goto_on_definition() void = {
	ensure_server();
	defer stop_server();
	const socket_path = get_test_socket();
	const c = connect(socket_path)!;
	defer close(&c);

	const init_resp = send_initialize(&c)!;
	defer json::finish(init_resp);
	send_initialized(&c)!;

	const file_path = "samples/simple.ha";
	const uri = path_to_uri(file_path);
	defer free(uri);

	const content = read_file_content(file_path);
	defer free(content);
	send_did_open(&c, uri, content)!;

	// Line 11 (0-indexed): "	const greeting = fmt::asprintf(...);"
	// Put cursor ON 'greeting' itself (the definition)
	// Position 7 is 'g' in 'greeting' (after tab + "const ")
	const resp = send_definition(&c, uri, 11, 7)!;
	defer json::finish(resp);

	const loc = match (parse_location(resp)) {
	case let l: test_location => yield l;
	case void => abort("Failed to parse location");
	};
	defer free_test_location(&loc);

	fmt::printfln(
		"Go-to-definition from definition itself (11:7) -> {}:{}",
		loc.start.line, loc.start.character,
	)!;

	assert(
		loc.start.line == 11,
		"Go-to-definition on the definition should return the definition itself"
	);
};

// Test go-to-definition on a loop variable
@test fn test_goto_loop_variable() void = {
	ensure_server();
	defer stop_server();
	const socket_path = get_test_socket();
	const c = connect(socket_path)!;
	defer close(&c);

	const init_resp = send_initialize(&c)!;
	defer json::finish(init_resp);
	send_initialized(&c)!;

	const file_path = "samples/simple.ha";
	const uri = path_to_uri(file_path);
	defer free(uri);

	const content = read_file_content(file_path);
	defer free(content);
	send_did_open(&c, uri, content)!;

	// Line 15 (0-indexed): "	for (i < count; i += 1) {"
	// Position 6 is the 'i' (after tab + "for (")
	// The 'i' here is a reference to the variable defined on line 14
	const resp = send_definition(&c, uri, 15, 6)!;
	defer json::finish(resp);

	const loc = match (parse_location(resp)) {
	case let l: test_location => yield l;
	case void => abort("Failed to parse location");
	};
	defer free_test_location(&loc);

	fmt::printfln(
		"Go-to-definition from loop var usage (15:6) -> definition at {}:{}",
		loc.start.line, loc.start.character
	)!;

	// Should point to line 14 where 'i' is defined
	// Line 14: "	let i: int = 0;"
	assert(loc.start.line == 14, "Should point to line 14 where i is defined");
};

// Test go-to-definition on a variable in nested scope
@test fn test_goto_nested_scope_variable() void = {
	ensure_server();
	defer stop_server();
	const socket_path = get_test_socket();
	const c = connect(socket_path)!;
	defer close(&c);

	const init_resp = send_initialize(&c)!;
	defer json::finish(init_resp);
	send_initialized(&c)!;

	const file_path = "samples/simple.ha";
	const uri = path_to_uri(file_path);
	defer free(uri);

	const content = read_file_content(file_path);
	defer free(content);
	send_did_open(&c, uri, content)!;

	// Line 26 (0-indexed): "		fmt::println(msg)!;"
	// Position 15 is 'm' in 'msg' (the reference)
	// The 'msg' here is defined in the if block on line 25
	const resp = send_definition(&c, uri, 26, 15)!;
	defer json::finish(resp);

	const loc = match (parse_location(resp)) {
	case let l: test_location => yield l;
	case void => abort("Failed to parse location");
	};
	defer free_test_location(&loc);

	fmt::printfln(
		"Go-to-definition from nested var usage (26:15) -> definition at {}:{}",
		loc.start.line, loc.start.character
	)!;

	// Should point to line 25 (0-indexed) where 'msg' is defined in the if block
	// Line 25 (0-indexed): "		const msg = "x is large";"
	assert(loc.start.line == 25, "Should point to line 25 where msg is defined");
};

// Test go-to-definition on top-level constant
@test fn test_goto_top_level_constant() void = {
	ensure_server();
	defer stop_server();
	const socket_path = get_test_socket();
	const c = connect(socket_path)!;
	defer close(&c);

	const init_resp = send_initialize(&c)!;
	defer json::finish(init_resp);
	send_initialized(&c)!;

	const file_path = "samples/simple.ha";
	const uri = path_to_uri(file_path);
	defer free(uri);

	const content = read_file_content(file_path);
	defer free(content);
	send_did_open(&c, uri, content)!;

	// TODO: test with a reference to the constant, no the declaration.
	// Line 4 (0-indexed): "const MESSAGE: str = "Hello, world!";"
	// Position 6 is 'M' in MESSAGE
	const resp = send_definition(&c, uri, 4, 6)!;
	defer json::finish(resp);

	const loc = match (parse_location(resp)) {
	case let l: test_location => yield l;
	case void => abort("Failed to parse location");
	};
	defer free_test_location(&loc);

	fmt::printfln(
		"Go-to-definition on top-level const (4:6) -> {}:{}",
		loc.start.line, loc.start.character
	)!;

	assert(loc.start.line == 4, "Should point to line 4 where MESSAGE is defined");

	const shutdown_resp = send_shutdown(&c)!;
	defer json::finish(shutdown_resp);
	send_exit(&c)!;
};

type test_diagnostic = struct {
	uri: str,
	line: uint,
	character: uint,
	message: str,
};

// Extract diagnostic info from notification params.
fn parse_diagnostic_notification(params: json::value) (test_diagnostic | void) = {
	if (!(params is json::object)) {
		return void;
	};
	let obj = params as json::object;

	// Extract URI
	const uri_ptr = match (json::get(&obj, "uri")) {
	case void => return void;
	case let v: *json::value => yield v;
	};
	const uri = match (*uri_ptr) {
	case let s: str => yield strings::dup(s)!;
	case => return void;
	};

	// Extract diagnostics array
	const diags_ptr = match (json::get(&obj, "diagnostics")) {
	case void => return void;
	case let v: *json::value => yield v;
	};
	const diags = match (*diags_ptr) {
	case let arr: []json::value => yield arr;
	case => return void;
	};

	if (len(diags) == 0) {
		// Empty diagnostics (cleared)
		return test_diagnostic {
			uri = uri,
			line = 0,
			character = 0,
			message = strings::dup("")!,
		};
	};

	const diag_obj = match (diags[0]) {
	case let o: json::object => yield o;
	case => return void;
	};

	const range_ptr = match (json::get(&diag_obj, "range")) {
	case void => return void;
	case let v: *json::value => yield v;
	};
	const range_obj = match (*range_ptr) {
	case let o: json::object => yield o;
	case => return void;
	};
	const start_ptr = match (json::get(&range_obj, "start")) {
	case void => return void;
	case let v: *json::value => yield v;
	};
	const start_obj = match (*start_ptr) {
	case let o: json::object => yield o;
	case => return void;
	};
	const line_ptr = match (json::get(&start_obj, "line")) {
	case void => return void;
	case let v: *json::value => yield v;
	};
	const line: uint = match (*line_ptr) {
	case let n: f64 => yield n: uint;
	case => return void;
	};
	const char_ptr = match (json::get(&start_obj, "character")) {
	case void => return void;
	case let v: *json::value => yield v;
	};
	const character: uint = match (*char_ptr) {
	case let n: f64 => yield n: uint;
	case => return void;
	};

	// Extract message
	const msg_ptr = match (json::get(&diag_obj, "message")) {
	case void => return void;
	case let v: *json::value => yield v;
	};
	const message = match (*msg_ptr) {
	case let s: str => yield strings::dup(s)!;
	case => return void;
	};

	return test_diagnostic {
		uri = uri,
		line = line,
		character = character,
		message = message,
	};
};

fn free_test_diagnostic(d: *test_diagnostic) void = {
	free(d.uri);
	free(d.message);
};

// Test that opening a file with invalid syntax sends a diagnostic.
@test fn test_diagnostics_on_invalid_syntax() void = {
	ensure_server();
	defer stop_server();
	const socket_path = get_test_socket();
	const c = connect(socket_path)!;
	defer close(&c);

	const init_resp = send_initialize(&c)!;
	defer json::finish(init_resp);
	send_initialized(&c)!;

	const file_path = "samples/invalid_syntax.ha";
	const uri = path_to_uri(file_path);
	defer free(uri);

	const content = read_file_content(file_path);
	defer free(content);
	send_did_open(&c, uri, content)!;

	// Server should send a publishDiagnostics notification.
	const notif = read_notification(&c)!;
	defer free_notification(&notif);

	fmt::printfln("Received notification: {}", notif.method)!;

	assert(
		notif.method == "textDocument/publishDiagnostics",
		"Should receive publishDiagnostics notification"
	);

	const diag = match (parse_diagnostic_notification(notif.params)) {
	case let d: test_diagnostic => yield d;
	case void => abort("Failed to parse diagnostic notification");
	};
	defer free_test_diagnostic(&diag);

	fmt::printfln(
		"Diagnostic: {}:{} - {}",
		diag.line, diag.character, diag.message
	)!;

	// Line 8 starts with a tab, then 'fmt'. Tab expands to col 8, 'fmt' starts at col 9.
	// After tab conversion: col 9 -> byte offset 1 (0-indexed after the tab).
	assert(diag.line == 7, "Diagnostic should point to line 7 (0-indexed)");
	assert(diag.character == 1, "Diagnostic should point to character 1 (start of 'fmt')");
	assert(len(diag.message) > 0, "Diagnostic message should not be empty");
};

// Test that opening a valid file clears diagnostics (sends empty array).
@test fn test_diagnostics_cleared_on_valid_file() void = {
	ensure_server();
	defer stop_server();
	const socket_path = get_test_socket();
	const c = connect(socket_path)!;
	defer close(&c);

	const init_resp = send_initialize(&c)!;
	defer json::finish(init_resp);
	send_initialized(&c)!;

	const file_path = "samples/simple.ha";
	const uri = path_to_uri(file_path);
	defer free(uri);

	const content = read_file_content(file_path);
	defer free(content);
	send_did_open(&c, uri, content)!;

	// Server should send a publishDiagnostics notification with empty diagnostics.
	const notif = read_notification(&c)!;
	defer free_notification(&notif);

	fmt::printfln("Received notification: {}", notif.method)!;

	assert(
		notif.method == "textDocument/publishDiagnostics",
		"Should receive publishDiagnostics notification"
	);

	const diag = match (parse_diagnostic_notification(notif.params)) {
	case let d: test_diagnostic => yield d;
	case void => abort("Failed to parse diagnostic notification");
	};
	defer free_test_diagnostic(&diag);

	assert(len(diag.message) == 0, "Valid file should have no diagnostic message");
};
