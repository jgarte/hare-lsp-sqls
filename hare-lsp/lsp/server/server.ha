// Copyright 2025 Hugo Osvaldo Barrera
// SPDX-License-Identifier: ISC
// LSP server main loop and message routing

use bufio;
use encoding::json;
use io;
use log;
use lsp;
use net;
use net::unix;
use os;
use strings;

type server_state = struct {
	initialized: bool,
	shutdown: bool,
	documents: document_cache,
};

// Result from document notification handlers.
// Contains URI and diagnostics to publish (empty array = clear diagnostics).
export type doc_diagnostics = struct {
	uri: str,
	diagnostics: []lsp::diagnostic,
};

// Start LSP server on a Unix socket.
export fn serve(socket_path: str) (void | lsp::error) = {
	log::printfln("Listening on {}", socket_path);

	const listener = match (unix::listen(socket_path)) {
	case let l: net::socket =>
		yield l;
	case let err: net::error =>
		log::printfln("Failed to listen: {}", net::strerror(err));
		return err;
	};
	defer net::close(listener)!;

	log::printfln("Listening for connections...");

	// Accept multiple connections in a loop, sequentially.
	// TODO: accept multiple clients. Needs real event loop (or just children).
	for (true) {
		const conn = match (unix::accept(listener)) {
		case let c: net::socket =>
			yield c;
		case let err: net::error =>
			log::printfln("Failed to accept: {}", net::strerror(err));
			return err;
		};
		defer net::close(conn)!;

		log::printfln("Client connected");

		let wbuf: [os::BUFSZ]u8 = [0...];
		let buffered_out = bufio::init(conn, [], wbuf);
		defer bufio::flush(&buffered_out): void;

		run_session(conn, &buffered_out)?;
		log::printfln("Connection closed, waiting for next client...");
	};
};

// Start LSP server on stdin/stdout.
export fn serve_stdio() (void | lsp::error) = {
	log::printfln("Running on stdio");
	// os::stdout is buffered.
	run_session(os::stdin, os::stdout)?;
};

// Run a single LSP session.
// output MUST be a buffered handle and shall be flushed after writing messages.
fn run_session(input: io::handle, output: io::handle) (void | lsp::error) = {
	let state = server_state {
		initialized = false,
		shutdown = false,
		documents = [],
	};
	defer free_cache(&state.documents);

	for (!state.shutdown) {
		const msg = match (lsp::read_message(input)) {
		case io::EOF =>
			log::printfln("Client disconnected");
			break;
		case let m: json::value =>
			yield m;
		case let err: lsp::error =>
			log::printfln("Error reading message: {}", lsp::strerror(err));
			continue;
		};
		defer json::finish(msg);

		const msg_str = json::dumpstr(msg);
		defer free(msg_str);
		log::printfln(">>> Incoming request: {}", msg_str);

		const req = match (lsp::parse_request(msg)) {
		case let r: lsp::request =>
			yield r;
		case let err: lsp::error =>
			log::printfln("Error parsing request: {}", lsp::strerror(err));
			continue;
		};
		defer free_request(&req);

		match (handle_request(output, &req, &state)) {
		case void =>
			void;
		case let err: lsp::error =>
			log::printfln("Error handling request: {}", lsp::strerror(err));
			break;
		};
	};
};

// Handle a single request.
fn handle_request(
	conn: io::handle,
	req: *lsp::request,
	state: *server_state,
) (void | lsp::error) = {
	log::printfln(">>> Handling method: {}", req.method);

	// Log request ID
	match (req.id) {
	case void =>
		log::printfln(">>> Request is a notification (no ID)");
	case let n: i64 =>
		log::printfln(">>> Request ID: {}", n);
	case let s: str =>
		log::printfln(">>> Request ID: \"{}\"", s);
	};

	// Log params if present
	match (req.params) {
	case void =>
		log::printfln(">>> No params");
	case let p: json::value =>
		const params_str = json::dumpstr(p);
		defer free(params_str);
		log::printfln(">>> Params: {}", params_str);
	};

	// Handle notifications (no response expected).
	if (req.id is void) {
		if (req.method == "initialized") {
			return;
		};
		if (req.method == "exit") {
			state.shutdown = true;
			return;
		};
		if (req.method == "textDocument/didOpen") {
			let result = handle_did_open(state, req.params)?;
			defer free(result.uri);
			defer lsp::free_diagnostics(result.diagnostics);
			publish_diagnostics(conn, &result)?;
			return;
		};
		if (req.method == "textDocument/didChange") {
			let result = handle_did_change(state, req.params)?;
			defer free(result.uri);
			defer lsp::free_diagnostics(result.diagnostics);
			publish_diagnostics(conn, &result)?;
			return;
		};
		if (req.method == "textDocument/didSave") {
			let result = handle_did_save(state, req.params)?;
			defer free(result.uri);
			defer lsp::free_diagnostics(result.diagnostics);
			publish_diagnostics(conn, &result)?;
			return;
		};
		if (req.method == "textDocument/didClose") {
			let result = handle_did_close(state, req.params)?;
			defer free(result.uri);
			defer lsp::free_diagnostics(result.diagnostics);
			publish_diagnostics(conn, &result)?;
			return;
		};
		log::printfln(">>> Unhandled notification: {}", req.method);
		return;
	};

	const resp = if (req.method == "initialize") {
		yield handle_initialize(req, state)?;
	} else if (req.method == "shutdown") {
		yield handle_shutdown(req, state)?;
	} else if (!state.initialized) {
		yield lsp::make_error_response(
			req.id,
			lsp::ERR_INVALID_REQUEST,
			"Server not initialized",
		)?;
	} else if (req.method == "textDocument/definition") {
		yield handle_definition_request(state, req)?;
	} else if (req.method == "textDocument/hover") {
		yield handle_hover_request(state, req)?;
	} else if (req.method == "textDocument/documentSymbol") {
		yield handle_document_symbol_request(state, req)?;
	} else {
		yield lsp::make_error_response(
			req.id,
			lsp::ERR_METHOD_NOT_FOUND,
			"Method not found",
		)?;
	};
	defer lsp::free_response(&resp);

	const resp_json = lsp::response_to_json(resp)?;
	defer json::finish(resp_json);

	lsp::write_message(conn, resp_json)?;
};

// Handle initialize request.
fn handle_initialize(req: *lsp::request, state: *server_state) (lsp::response | lsp::error) = {
	log::printfln("Initializing server");

	state.initialized = true;

	let capabilities = json::newobject();
	json::put(&capabilities, "textDocumentSync", 1: f64)?;  // 1: no incremental
	json::put(&capabilities, "definitionProvider", true)?;
	json::put(&capabilities, "hoverProvider", true)?;
	json::put(&capabilities, "documentSymbolProvider", true)?;

	let result = json::newobject();
	json::put(&result, "capabilities", capabilities)?;

	return lsp::make_response(req.id, result);
};

// Handle shutdown request.
fn handle_shutdown(req: *lsp::request, state: *server_state) (lsp::response | lsp::error) = {
	log::printfln("Shutdown requested");
	return lsp::make_response(req.id, json::_null);
};

// Handle textDocument/definition request.
fn handle_definition_request(state: *server_state, req: *lsp::request) (lsp::response | lsp::error) = {
	const params = match (req.params) {
	case void =>
		return lsp::make_error_response(req.id,
			lsp::ERR_INVALID_PARAMS, "Missing params");
	case let p: json::value =>
		yield parse_text_document_position_params(p)?;
	};

	const result = match (handle_definition(&state.documents, params)) {
	case let r: json::value =>
		yield r;
	case let err: lsp::error =>
		const msg = lsp::strerror(err);
		return lsp::make_error_response(req.id, lsp::ERR_INTERNAL_ERROR, msg);
	};

	return lsp::make_response(req.id, result);
};

// Handle textDocument/hover request.
fn handle_hover_request(state: *server_state, req: *lsp::request) (lsp::response | lsp::error) = {
	const params = match (req.params) {
	case void =>
		return lsp::make_error_response(req.id,
			lsp::ERR_INVALID_PARAMS, "Missing params");
	case let p: json::value =>
		yield parse_text_document_position_params(p)?;
	};

	const result = match (handle_hover(&state.documents, params)) {
	case let r: json::value =>
		yield r;
	case let err: lsp::error =>
		const msg = lsp::strerror(err);
		return lsp::make_error_response(req.id, lsp::ERR_INTERNAL_ERROR, msg);
	};

	return lsp::make_response(req.id, result);
};

// Handle textDocument/documentSymbol request.
fn handle_document_symbol_request(state: *server_state, req: *lsp::request) (lsp::response | lsp::error) = {
	const uri = match (req.params) {
	case void =>
		return lsp::make_error_response(req.id,
			lsp::ERR_INVALID_PARAMS, "Missing params");
	case let p: json::value =>
		yield parse_text_document_uri(p)?;
	};

	const result = match (handle_document_symbol(&state.documents, uri)) {
	case let r: json::value =>
		yield r;
	case let err: lsp::error =>
		const msg = lsp::strerror(err);
		return lsp::make_error_response(req.id, lsp::ERR_INTERNAL_ERROR, msg);
	};

	return lsp::make_response(req.id, result);
};

// Parse textDocument.uri from params JSON.
fn parse_text_document_uri(val: json::value) (str | lsp::error) = {
	if (!(val is json::object)) {
		return lsp::invalid_params;
	};

	let obj = val as json::object;

	const text_doc_val = json::get(&obj, "textDocument");
	if (text_doc_val is void) {
		return lsp::invalid_params;
	};
	const text_doc_ptr = text_doc_val as *json::value;
	if (!(*text_doc_ptr is json::object)) {
		return lsp::invalid_params;
	};
	let text_doc_obj = *text_doc_ptr as json::object;

	const uri_val = json::get(&text_doc_obj, "uri");
	if (uri_val is void) {
		return lsp::invalid_params;
	};
	const uri_ptr = uri_val as *json::value;
	if (!(*uri_ptr is str)) {
		return lsp::invalid_params;
	};
	return *uri_ptr as str;
};

// Parse text document position params from JSON.
fn parse_text_document_position_params(val: json::value) (lsp::text_document_position_params | lsp::error) = {
	if (!(val is json::object)) {
		return lsp::invalid_params;
	};

	let obj = val as json::object;

	const text_doc_val = json::get(&obj, "textDocument");
	if (text_doc_val is void) {
		return lsp::invalid_params;
	};
	const text_doc_ptr = text_doc_val as *json::value;
	if (!(*text_doc_ptr is json::object)) {
		return lsp::invalid_params;
	};
	let text_doc_obj = *text_doc_ptr as json::object;

	const uri_val = json::get(&text_doc_obj, "uri");
	if (uri_val is void) {
		return lsp::invalid_params;
	};
	const uri_ptr = uri_val as *json::value;
	if (!(*uri_ptr is str)) {
		return lsp::invalid_params;
	};
	const uri = *uri_ptr as str;

	const pos_val = json::get(&obj, "position");
	if (pos_val is void) {
		return lsp::invalid_params;
	};
	const pos_ptr = pos_val as *json::value;
	if (!(*pos_ptr is json::object)) {
		return lsp::invalid_params;
	};
	let pos_obj = *pos_ptr as json::object;

	const line_val = json::get(&pos_obj, "line");
	if (line_val is void) {
		return lsp::invalid_params;
	};
	const line_ptr = line_val as *json::value;
	if (!(*line_ptr is f64)) {
		return lsp::invalid_params;
	};
	const line = (*line_ptr as f64): uint;

	const char_val = json::get(&pos_obj, "character");
	if (char_val is void) {
		return lsp::invalid_params;
	};
	const char_ptr = char_val as *json::value;
	if (!(*char_ptr is f64)) {
		return lsp::invalid_params;
	};
	const character = (*char_ptr as f64): uint;

	return lsp::text_document_position_params {
		text_document = lsp::text_document_identifier {
			uri = uri,
		},
		position = lsp::position {
			line = line,
			character = character,
		},
	};
};

// Free request resources.
fn free_request(req: *lsp::request) void = {
	free(req.jsonrpc);
	free(req.method);
	match (req.id) {
	case void => void;
	case let s: str =>
		free(s);
	case => void;
	};
	match (req.params) {
	case void => void;
	case let p: json::value =>
		json::finish(p);
	};
};

// Handle textDocument/didOpen notification.
fn handle_did_open(state: *server_state, params: (json::value | void)) (doc_diagnostics | lsp::error) = {
	const params_obj = match (params) {
	case let p: json::value =>
		yield p;
	case void =>
		return lsp::invalid_params;
	};

	if (!(params_obj is json::object)) {
		return lsp::invalid_params;
	};
	let obj = params_obj as json::object;

	// Extract textDocument.uri and textDocument.text.
	const text_doc_val = json::get(&obj, "textDocument");
	if (text_doc_val is void) {
		return lsp::invalid_params;
	};
	const text_doc_ptr = text_doc_val as *json::value;
	if (!(*text_doc_ptr is json::object)) {
		return lsp::invalid_params;
	};
	let text_doc_obj = *text_doc_ptr as json::object;

	const uri_val = json::get(&text_doc_obj, "uri");
	if (uri_val is void) {
		return lsp::invalid_params;
	};
	const uri_ptr = uri_val as *json::value;
	if (!(*uri_ptr is str)) {
		return lsp::invalid_params;
	};
	const uri = *uri_ptr as str;

	const text_val = json::get(&text_doc_obj, "text");
	if (text_val is void) {
		return lsp::invalid_params;
	};
	const text_ptr = text_val as *json::value;
	if (!(*text_ptr is str)) {
		return lsp::invalid_params;
	};
	const text = *text_ptr as str;

	log::printfln(">>> didOpen: {}", uri);

	const content = strings::toutf8(text);
	const content_dup: []u8 = alloc(content...)?;

	match (add_document(&state.documents, uri, content_dup)) {
	case let diag: lsp::diagnostic =>
		return doc_diagnostics {
			uri = strings::dup(uri)?,
			diagnostics = alloc([diag])?,
		};
	case void =>
		return doc_diagnostics {
			uri = strings::dup(uri)?,
			diagnostics = [],
		};
	case let err: lsp::error =>
		return err;
	};
};

// Handle textDocument/didChange notification.
fn handle_did_change(state: *server_state, params: (json::value | void)) (doc_diagnostics | lsp::error) = {
	const params_obj = match (params) {
	case let p: json::value =>
		yield p;
	case void =>
		return lsp::invalid_params;
	};

	if (!(params_obj is json::object)) {
		return lsp::invalid_params;
	};
	let obj = params_obj as json::object;

	// Extract textDocument.uri.
	const text_doc_val = json::get(&obj, "textDocument");
	if (text_doc_val is void) {
		return lsp::invalid_params;
	};
	const text_doc_ptr = text_doc_val as *json::value;
	if (!(*text_doc_ptr is json::object)) {
		return lsp::invalid_params;
	};
	let text_doc_obj = *text_doc_ptr as json::object;

	const uri_val = json::get(&text_doc_obj, "uri");
	if (uri_val is void) {
		return lsp::invalid_params;
	};
	const uri_ptr = uri_val as *json::value;
	if (!(*uri_ptr is str)) {
		return lsp::invalid_params;
	};
	const uri = *uri_ptr as str;

	// Extract contentChanges[0].text (full sync mode).
	const changes_val = json::get(&obj, "contentChanges");
	if (changes_val is void) {
		return lsp::invalid_params;
	};
	const changes_ptr = changes_val as *json::value;
	if (!(*changes_ptr is []json::value)) {
		return lsp::invalid_params;
	};
	const changes = *changes_ptr as []json::value;
	if (len(changes) == 0) {
		return lsp::invalid_params;
	};

	if (!(changes[0] is json::object)) {
		return lsp::invalid_params;
	};
	let change_obj = changes[0] as json::object;

	const text_val = json::get(&change_obj, "text");
	if (text_val is void) {
		return lsp::invalid_params;
	};
	const text_ptr = text_val as *json::value;
	if (!(*text_ptr is str)) {
		return lsp::invalid_params;
	};
	const text = *text_ptr as str;

	log::printfln(">>> didChange: {}", uri);

	const content = strings::toutf8(text);
	const content_dup: []u8 = alloc(content...)?;

	match (update_document(&state.documents, uri, content_dup)) {
	case let diag: lsp::diagnostic =>
		return doc_diagnostics {
			uri = strings::dup(uri)?,
			diagnostics = alloc([diag])?,
		};
	case void =>
		return doc_diagnostics {
			uri = strings::dup(uri)?,
			diagnostics = [],
		};
	case let err: lsp::error =>
		return err;
	};
};

// Handle textDocument/didSave notification.
fn handle_did_save(state: *server_state, params: (json::value | void)) (doc_diagnostics | lsp::error) = {
	const params_obj = match (params) {
	case let p: json::value =>
		yield p;
	case void =>
		return lsp::invalid_params;
	};

	if (!(params_obj is json::object)) {
		return lsp::invalid_params;
	};
	let obj = params_obj as json::object;

	// Extract textDocument.uri.
	const text_doc_val = json::get(&obj, "textDocument");
	if (text_doc_val is void) {
		return lsp::invalid_params;
	};
	const text_doc_ptr = text_doc_val as *json::value;
	if (!(*text_doc_ptr is json::object)) {
		return lsp::invalid_params;
	};
	let text_doc_obj = *text_doc_ptr as json::object;

	const uri_val = json::get(&text_doc_obj, "uri");
	if (uri_val is void) {
		return lsp::invalid_params;
	};
	const uri_ptr = uri_val as *json::value;
	if (!(*uri_ptr is str)) {
		return lsp::invalid_params;
	};
	const uri = *uri_ptr as str;

	log::printfln(">>> didSave: {}", uri);

	// Re-parse the document.
	match (reparse_document(&state.documents, uri)) {
	case let diag: lsp::diagnostic =>
		return doc_diagnostics {
			uri = strings::dup(uri)?,
			diagnostics = alloc([diag])?,
		};
	case void =>
		return doc_diagnostics {
			uri = strings::dup(uri)?,
			diagnostics = [],
		};
	case let err: lsp::error =>
		return err;
	};
};

// Handle textDocument/didClose notification.
fn handle_did_close(state: *server_state, params: (json::value | void)) (doc_diagnostics | lsp::error) = {
	const params_obj = match (params) {
	case let p: json::value =>
		yield p;
	case void =>
		return lsp::invalid_params;
	};

	if (!(params_obj is json::object)) {
		return lsp::invalid_params;
	};
	let obj = params_obj as json::object;

	// Extract textDocument.uri.
	const text_doc_val = json::get(&obj, "textDocument");
	if (text_doc_val is void) {
		return lsp::invalid_params;
	};
	const text_doc_ptr = text_doc_val as *json::value;
	if (!(*text_doc_ptr is json::object)) {
		return lsp::invalid_params;
	};
	let text_doc_obj = *text_doc_ptr as json::object;

	const uri_val = json::get(&text_doc_obj, "uri");
	if (uri_val is void) {
		return lsp::invalid_params;
	};
	const uri_ptr = uri_val as *json::value;
	if (!(*uri_ptr is str)) {
		return lsp::invalid_params;
	};
	const uri = *uri_ptr as str;

	log::printfln(">>> didClose: {}", uri);

	// Remove from cache.
	remove_document(&state.documents, uri);

	// Empty diagnostics clear them
	return doc_diagnostics {
		uri = strings::dup(uri)?,
		diagnostics = [],
	};
};
