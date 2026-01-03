// Copyright 2025 Hugo Osvaldo Barrera
// SPDX-License-Identifier: ISC
// Lightweight LSP test client

use bufio;
use encoding::json;
use io;
use log;
use lsp;
use net;
use net::unix;
use os;
use strings;

// Client. For testing purposes.
export type test_client = struct {
	conn: net::socket,
	wbuf: *[os::BUFSZ]u8,
	stream: *bufio::stream,
	next_id: i64,
};

// Connect to LSP server via Unix socket.
export fn connect(socket_path: str) (test_client | lsp::error) = {
	const conn = match (unix::connect(socket_path)) {
	case let c: net::socket =>
		yield c;
	case let err: net::error =>
		return err;
	};

	let wbuf: *[os::BUFSZ]u8 = alloc([0...])!;
	let stream: *bufio::stream = alloc(bufio::init(conn, [], wbuf))!;

	return test_client {
		conn = conn,
		wbuf = wbuf,
		stream = stream,
		next_id = 1,
	};
};

// Close the connection.
export fn close(client: *test_client) void = {
	bufio::flush(client.stream): void;
	net::close(client.conn)!;
	free(client.stream);
	free(client.wbuf);
};

// Send a request and wait for response (synchronous).
// XXX: Skips any notifications received before the response.
fn send_request(
	client: *test_client,
	method: str,
	params: (json::value | void),
) (json::value | lsp::error) = {
	const req = lsp::request {
		jsonrpc = "2.0",
		id = client.next_id,
		method = method,
		params = params,
	};
	client.next_id += 1;

	const req_json = lsp::request_to_json(req)?;
	defer json::finish(req_json);

	lsp::write_message(client.stream, req_json)?;

	// Read messages until we get a response (skip notifications).
	for (true) {
		const resp_val = match (lsp::read_message(client.conn)) {
		case io::EOF =>
			return lsp::incomplete_message;
		case let v: json::value =>
			yield v;
		case let err: lsp::error =>
			return err;
		};

		// Check if this is a notification (has "method" field, no "id").
		if (resp_val is json::object) {
			let obj = resp_val as json::object;
			const has_method = !(json::get(&obj, "method") is void);
			const has_id = !(json::get(&obj, "id") is void);

			if (has_method && !has_id) {
				// Notification: skip it.
				json::finish(resp_val);
				continue;
			};
		};

		defer json::finish(resp_val);

		const resp = lsp::parse_response(resp_val)?;
		defer lsp::free_response(&resp);

		match (resp.error_val) {
		case void =>
			void;
		case let err: lsp::response_error =>
			log::printfln("LSP error: {} (code {})", err.message, err.code);
			return lsp::invalid_request;
		};

		match (resp.result) {
		case void =>
			return json::_null;
		case let r: json::value =>
			return json::dup(r)?;
		};
	};
};

// Send initialize request.
export fn send_initialize(client: *test_client) (json::value | lsp::error) = {
	// Only essential parameters her. TODO: others.
	let params = json::newobject();
	json::put(&params, "processId", json::_null)?; // Null PID keep server alive cross-sandbox.

	let capabilities = json::newobject();
	json::put(&params, "capabilities", capabilities)?;

	defer json::finish(params);

	return send_request(client, "initialize", params);
};

// Send initialized notification (no response expected).
export fn send_initialized(client: *test_client) (void | lsp::error) = {
	const req = lsp::request {
		jsonrpc = "2.0",
		id = void, // Notification
		method = "initialized",
		params = json::newobject(),
	};

	const req_json = lsp::request_to_json(req)?;
	defer json::finish(req_json);

	lsp::write_message(client.stream, req_json)?;
};

// Send textDocument/didOpen notification.
export fn send_did_open(client: *test_client, uri: str, content: str) (void | lsp::error) = {
	let text_doc = json::newobject();
	json::put(&text_doc, "uri", strings::dup(uri)?)?;
	json::put(&text_doc, "languageId", strings::dup("hare")?)?;
	json::put(&text_doc, "version", 1: f64)?;
	json::put(&text_doc, "text", strings::dup(content)?)?;

	let params = json::newobject();
	json::put(&params, "textDocument", text_doc)?;

	const req = lsp::request {
		jsonrpc = "2.0",
		id = void, // Notification
		method = "textDocument/didOpen",
		params = params,
	};

	const req_json = lsp::request_to_json(req)?;
	defer json::finish(req_json);

	lsp::write_message(client.stream, req_json)?;
};

// Send textDocument/definition request.
export fn send_definition(
	client: *test_client,
	uri: str,
	line: uint,
	character: uint,
) (json::value | lsp::error) = {
	let params = json::newobject();

	let text_doc = json::newobject();
	json::put(&text_doc, "uri", strings::dup(uri)?)?;
	json::put(&params, "textDocument", text_doc)?;

	let pos = json::newobject();
	json::put(&pos, "line", line: f64)?;
	json::put(&pos, "character", character: f64)?;
	json::put(&params, "position", pos)?;

	defer json::finish(params);

	return send_request(client, "textDocument/definition", params);
};

// Send textDocument/hover request.
export fn send_hover(
	client: *test_client,
	uri: str,
	line: uint,
	character: uint,
) (json::value | lsp::error) = {
	let params = json::newobject();

	let text_doc = json::newobject();
	json::put(&text_doc, "uri", strings::dup(uri)?)?;
	json::put(&params, "textDocument", text_doc)?;

	let pos = json::newobject();
	json::put(&pos, "line", line: f64)?;
	json::put(&pos, "character", character: f64)?;
	json::put(&params, "position", pos)?;

	defer json::finish(params);

	return send_request(client, "textDocument/hover", params);
};

// Send shutdown request.
export fn send_shutdown(client: *test_client) (json::value | lsp::error) = {
	return send_request(client, "shutdown", void);
};

// Send exit notification.
export fn send_exit(client: *test_client) (void | lsp::error) = {
	const req = lsp::request {
		jsonrpc = "2.0",
		id = void, // Notification
		method = "exit",
		params = void,
	};

	const req_json = lsp::request_to_json(req)?;
	defer json::finish(req_json);

	lsp::write_message(client.stream, req_json)?;
};

// Received notification from server.
export type notification = struct {
	method: str,
	params: json::value,
};

// Read a notification from the server (for receiving diagnostics, etc.).
export fn read_notification(client: *test_client) (notification | lsp::error) = {
	const msg = match (lsp::read_message(client.conn)) {
	case io::EOF =>
		return lsp::incomplete_message;
	case let v: json::value =>
		yield v;
	case let err: lsp::error =>
		return err;
	};
	defer json::finish(msg);

	if (!(msg is json::object)) {
		return lsp::invalid_request;
	};
	let obj = msg as json::object;

	// Method field indicates notification, not response.
	const method_val = json::get(&obj, "method");
	if (method_val is void) {
		return lsp::invalid_request;
	};
	const method_ptr = method_val as *json::value;
	if (!(*method_ptr is str)) {
		return lsp::invalid_request;
	};
	const method = strings::dup(*method_ptr as str)?;

	let params: json::value = json::_null;
	const params_val = json::get(&obj, "params");
	if (!(params_val is void)) {
		const params_ptr = params_val as *json::value;
		params = json::dup(*params_ptr)?;
	};

	return notification {
		method = method,
		params = params,
	};
};

// Free notification resources.
export fn free_notification(n: *notification) void = {
	free(n.method);
	json::finish(n.params);
};
