// Copyright 2025 Hugo Osvaldo Barrera
// SPDX-License-Identifier: ISC
// JSON-RPC 2.0 protocol implementation for LSP

use bufio;
use encoding::json;
use fmt;
use io;
use memio;
use strings;

export type invalid_header = !void;
export type missing_content_length = !void;
export type incomplete_message = !void;
export type invalid_request = !void;
export type invalid_params = !void;

// JSON-RPC request ID (can be number or string).
export type request_id = (i64 | str | void);

// JSON-RPC request.
export type request = struct {
	jsonrpc: str, // Must be "2.0"
	id: request_id,
	method: str,
	params: (json::value | void),
};

// JSON-RPC response.
export type response = struct {
	jsonrpc: str, // Must be "2.0"
	id: request_id,
	result: (json::value | void),
	error_val: (response_error | void),
};

// JSON-RPC error object.
export type response_error = struct {
	code: int,
	message: str,
	data: (json::value | void),
};

// JSON-RPC notification (request without ID).
export type notification = struct {
	jsonrpc: str,
	method: str,
	params: (json::value | void),
};

// Message types.
export type message = (request | response | notification);

// Read a JSON-RPC message from a stream.
// Format: Content-Length: <length>\r\n\r\n<json>
export fn read_message(stream: io::handle) (json::value | io::EOF | error) = {
	// Read headers until we find Content-Length
	let content_length: (size | void) = void;

	let buf: [256]u8 = [0...];
	let line_buf = memio::dynamic();
	defer io::close(&line_buf)!;

	// Read headers line by line (the protocol allows for other headers).
	for (true) {
		memio::reset(&line_buf);

		// Read until CRLF.
		let found_cr = false;
		for (true) {
			match (io::read(stream, buf[..1])?) {
			case io::EOF =>
				return io::EOF;
			case let n: size =>
				if (n == 0) {
					return io::EOF;
				};
				const b = buf[0];
				if (b == '\r') {
					found_cr = true;
					continue;
				};
				if (b == '\n' && found_cr) {
					break;
				};
				if (found_cr) {
					// We had a \r but not \n, put it back.
					// Not really sure if this is really valid.
					memio::appendrune(&line_buf, '\r')!;
					found_cr = false;
				};
				memio::appendrune(&line_buf, b: rune)!;
			};
		};

		const line = memio::string(&line_buf)!;

		if (len(line) == 0) {
			// Empty line: end of headers.
			break;
		};

		const header_name = "Content-Length: ";
		if (strings::hasprefix(line, header_name)) {
			const value_str = strings::sub(line,
				len(header_name), strings::end);
			match (parse_size(value_str)) {
			case let n: size =>
				content_length = n;
			case =>
				return invalid_header;
			};
		};
		// Else: ignore other headers.
	};

	if (content_length is void) {
		return missing_content_length;
	};

	const length = content_length as size;

	// Read JSON body.
	let content_buf: []u8 = alloc([0...], length)?;
	defer free(content_buf);

	match (io::readall(stream, content_buf)?) {
	case io::EOF =>
		return io::EOF;
	case let n: size =>
		if (n != length) {
			return incomplete_message;
		};
	};

	const content_str = strings::fromutf8(content_buf)!;
	return json::loadstr(content_str)?;
};

// Write a JSON-RPC message to a stream.
export fn write_message(stream: io::handle, val: json::value) (void | error) = {
	const json_str = json::dumpstr(val);
	defer free(json_str);

	const content_bytes = strings::toutf8(json_str);
	const content_length = len(content_bytes);

	fmt::fprintf(stream, "Content-Length: {}\r\n\r\n", content_length)?;
	io::writeall(stream, content_bytes)?;

	bufio::flush(stream)?;
};

// Parse a JSON value as a request.
export fn parse_request(val: json::value) (request | error) = {
	// FIXME: This function leaks memory if parsing fails partway through
	// (e.g., jsonrpc is allocated but method extraction fails).

	if (!(val is json::object)) {
		return invalid_request;
	};

	let obj = val as json::object;

	const jsonrpc_val = json::get(&obj, "jsonrpc");
	if (jsonrpc_val is void) {
		return invalid_request;
	};
	const jsonrpc_ptr = jsonrpc_val as *json::value;
	if (!(*jsonrpc_ptr is str)) {
		return invalid_request;
	};
	const jsonrpc = strings::dup(*jsonrpc_ptr as str)?;

	const method_val = json::get(&obj, "method");
	if (method_val is void) {
		return invalid_request;
	};
	const method_ptr = method_val as *json::value;
	if (!(*method_ptr is str)) {
		return invalid_request;
	};
	const method = strings::dup(*method_ptr as str)?;

	let id: request_id = void;
	const id_val = json::get(&obj, "id");
	if (!(id_val is void)) {
		const id_ptr = id_val as *json::value;
		match (*id_ptr) {
		case let n: f64 =>
			id = n: i64;
		case let s: str =>
			id = strings::dup(s)?;
		case =>
			return invalid_request;
		};
	};

	let params: (json::value | void) = void;
	const params_val = json::get(&obj, "params");
	if (!(params_val is void)) {
		const params_ptr = params_val as *json::value;
		params = json::dup(*params_ptr)?;
	};

	return request {
		jsonrpc = jsonrpc,
		id = id,
		method = method,
		params = params,
	};
};

// Create a success response.
export fn make_response(id: request_id, result: json::value) (response | error) = {
	return response {
		jsonrpc = strings::dup("2.0")?,
		id = id,
		result = result,
		error_val = void,
	};
};

// Create an error response.
export fn make_error_response(id: request_id, code: int, message: str) (response | error) = {
	return response {
		jsonrpc = strings::dup("2.0")?,
		id = id,
		result = void,
		error_val = response_error {
			code = code,
			message = strings::dup(message)?,  // Duplicate to take ownership.
			data = void,
		},
	};
};

// Serialize a response to JSON.
export fn response_to_json(resp: response) (json::value | nomem) = {
	let obj = json::newobject();

	json::put(&obj, "jsonrpc", strings::dup(resp.jsonrpc)?)?;

	match (resp.id) {
	case void =>
		json::put(&obj, "id", json::_null)?;
	case let n: i64 =>
		json::put(&obj, "id", n: f64)?;
	case let s: str =>
		json::put(&obj, "id", strings::dup(s)?)?;
	};

	// JSON-RPC: response has either result or error, not both.
	match (resp.error_val) {
	case void =>
		match (resp.result) {
		case void =>
			json::put(&obj, "result", json::_null)?;
		case let v: json::value =>
			json::put(&obj, "result", json::dup(v)?)?;
		};
	case let err: response_error =>
		let err_obj = json::newobject();
		json::put(&err_obj, "code", err.code: f64)?;
		json::put(&err_obj, "message", strings::dup(err.message)?)?;
		match (err.data) {
		case void =>
			void;
		case let v: json::value =>
			json::put(&err_obj, "data", json::dup(v)?)?;
		};
		json::put(&obj, "error", err_obj)?;
	};

	return obj;
};

// Free request resources.
export fn free_request(req: *request) void = {
	free(req.jsonrpc);
	match (req.id) {
	case void => void;
	case let s: str =>
		free(s);
	case => void;
	};
	free(req.method);
	match (req.params) {
	case void => void;
	case let p: json::value =>
		json::finish(p);
	};
};

// Helper to parse size from string.
fn parse_size(s: str) (size | void) = {
	let result: size = 0;
	const bytes = strings::toutf8(s);
	if (len(bytes) == 0) {
		return;
	};
	for (let i = 0z; i < len(bytes); i += 1) {
		const c = bytes[i];
		if (c >= '0' && c <= '9') {
			result = result * 10 + ((c - '0'): size);
		} else {
			return;
		};
	};
	return result;
};

// Serialize a request to JSON (for client/testing only).
export fn request_to_json(req: request) (json::value | nomem) = {
	let obj = json::newobject();

	json::put(&obj, "jsonrpc", strings::dup(req.jsonrpc)?)?;

	match (req.id) {
	case void =>
		void; // Notifications don't have ID
	case let n: i64 =>
		json::put(&obj, "id", n: f64)?;
	case let s: str =>
		json::put(&obj, "id", strings::dup(s)?)?;
	};

	json::put(&obj, "method", strings::dup(req.method)?)?;

	match (req.params) {
	case void =>
		void;
	case let v: json::value =>
		json::put(&obj, "params", json::dup(v)?)?;
	};

	return obj;
};

// Parse a JSON value as a response.
export fn parse_response(val: json::value) (response | error) = {
	// FIXME: This function leaks memory if parsing fails partway through.

	if (!(val is json::object)) {
		return invalid_request;
	};

	let obj = val as json::object;

	const jsonrpc_val = json::get(&obj, "jsonrpc");
	if (jsonrpc_val is void) {
		return invalid_request;
	};
	const jsonrpc_ptr = jsonrpc_val as *json::value;
	if (!(*jsonrpc_ptr is str)) {
		return invalid_request;
	};
	const jsonrpc = strings::dup(*jsonrpc_ptr as str)?;

	let id: request_id = void;
	const id_val = json::get(&obj, "id");
	if (!(id_val is void)) {
		const id_ptr = id_val as *json::value;
		match (*id_ptr) {
		case let n: f64 =>
			id = n: i64;
		case let s: str =>
			id = strings::dup(s)?;
		case json::_null =>
			id = void;
		case =>
			return invalid_request;
		};
	};

	let result: (json::value | void) = void;
	const result_val = json::get(&obj, "result");
	if (!(result_val is void)) {
		const result_ptr = result_val as *json::value;
		result = json::dup(*result_ptr)?;
	};

	let error_val: (response_error | void) = void;
	const error_obj_val = json::get(&obj, "error");
	if (!(error_obj_val is void)) {
		const error_obj_ptr = error_obj_val as *json::value;
		if (!(*error_obj_ptr is json::object)) {
			return invalid_request;
		};
		let error_obj = *error_obj_ptr as json::object;

		const code_val = json::get(&error_obj, "code");
		if (code_val is void) {
			return invalid_request;
		};
		const code_ptr = code_val as *json::value;
		if (!(*code_ptr is f64)) {
			return invalid_request;
		};
		const code = (*code_ptr as f64): int;

		const msg_val = json::get(&error_obj, "message");
		if (msg_val is void) {
			return invalid_request;
		};
		const msg_ptr = msg_val as *json::value;
		if (!(*msg_ptr is str)) {
			return invalid_request;
		};
		const message = strings::dup(*msg_ptr as str)?;

		let data: (json::value | void) = void;
		const data_val = json::get(&error_obj, "data");
		if (!(data_val is void)) {
			const data_ptr = data_val as *json::value;
			data = json::dup(*data_ptr)?;
		};

		error_val = response_error {
			code = code,
			message = message,
			data = data,
		};
	};

	return response {
		jsonrpc = jsonrpc,
		id = id,
		result = result,
		error_val = error_val,
	};
};

// Free response resources.
export fn free_response(resp: *response) void = {
	free(resp.jsonrpc);
	match (resp.id) {
	case void => void;
	case let s: str =>
		free(s);
	case => void;
	};
	match (resp.result) {
	case void => void;
	case let r: json::value =>
		json::finish(r);
	};
	match (resp.error_val) {
	case void => void;
	case let e: response_error =>
		free(e.message);
		match (e.data) {
		case void => void;
		case let d: json::value =>
			json::finish(d);
		};
	};
};

// Serialize a notification to JSON.
export fn notification_to_json(method: str, params: json::value) (json::value | nomem) = {
	let obj = json::newobject();
	json::put(&obj, "jsonrpc", strings::dup("2.0")?)?;
	json::put(&obj, "method", strings::dup(method)?)?;
	json::put(&obj, "params", params)?;
	return obj;
};

// Send a notification to a stream.
export fn send_notification(stream: io::handle, method: str, params: json::value) (void | error) = {
	let notification = notification_to_json(method, params)?;
	defer json::finish(notification);
	return write_message(stream, notification);
};
