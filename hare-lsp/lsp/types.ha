// Copyright 2025 Hugo Osvaldo Barrera
// SPDX-License-Identifier: ISC
// Core LSP types and data structures

use encoding::json;
use fs;
use hare::lex;
use io;
use net;
use strings;

// LSP error codes.
export def ERR_PARSE_ERROR: int = -32700;
export def ERR_INVALID_REQUEST: int = -32600;
export def ERR_METHOD_NOT_FOUND: int = -32601;
export def ERR_INVALID_PARAMS: int = -32602;
export def ERR_INTERNAL_ERROR: int = -32603;
export def ERR_REQUEST_CANCELLED: int = -32800; // Request cancelled by client.
export def ERR_CONTENT_MODIFIED: int = -32801; // Content modified, request invalid

export type invalid_uri = !void;
export type symbol_not_found = !void;
export type parse_failed = !void;

// All possible LSP errors
export type error = !(
	invalid_uri |
	symbol_not_found |
	parse_failed |
	invalid_header |
	missing_content_length |
	incomplete_message |
	invalid_request |
	invalid_params |
	json::error |
	io::error |
	net::error |
	fs::error |
	nomem
);

// LSP position (0-indexed line and character).
export type position = struct {
	line: uint,
	character: uint,
};

// LSP range (start and end positions).
export type range = struct {
	start: position,
	end: position,
};

// LSP location (URI + range).
export type location = struct {
	uri: str,
	range: range,
};

// Document URI (file:// scheme).
export type document_uri = str;

// LSP text document identifier.
export type text_document_identifier = struct {
	uri: document_uri,
};

// LSP text document position params (for definition, hover, etc.).
export type text_document_position_params = struct {
	text_document: text_document_identifier,
	position: position,
};

// Hover result content.
export type markup_content = struct {
	kind: str, // "plaintext" or "markdown"
	value: str,
};

// Hover response.
export type hover = struct {
	contents: markup_content,
	range: (range | void),
};

// Symbol kind enumeration.
export type symbol_kind = enum uint {
	FILE = 1,
	MODULE = 2,
	NAMESPACE = 3,
	PACKAGE = 4,
	CLASS = 5,
	METHOD = 6,
	PROPERTY = 7,
	FIELD = 8,
	CONSTRUCTOR = 9,
	ENUM = 10,
	INTERFACE = 11,
	FUNCTION = 12,
	VARIABLE = 13,
	CONSTANT = 14,
	STRING = 15,
	NUMBER = 16,
	BOOLEAN = 17,
	ARRAY = 18,
	OBJECT = 19,
	KEY = 20,
	NULL = 21,
	ENUM_MEMBER = 22,
	STRUCT = 23,
	EVENT = 24,
	OPERATOR = 25,
	TYPE_PARAMETER = 26,
};

// Internal symbol representation for our symbol table.
export type symbol = struct {
	name: str,
	kind: symbol_kind,
	location: location,
	type_info: str, // Formatted type string (from hare::unparse).
	docs: str, // Documentation comment (raw text).
};

// Convert symbol kind to human-readable string
export fn symbol_kind_to_string(kind: symbol_kind) str = {
	switch (kind) {
	case symbol_kind::FILE =>
		return "File";
	case symbol_kind::MODULE =>
		return "Module";
	case symbol_kind::NAMESPACE =>
		return "Namespace";
	case symbol_kind::PACKAGE =>
		return "Package";
	case symbol_kind::CLASS =>
		return "Class";
	case symbol_kind::METHOD =>
		return "Method";
	case symbol_kind::PROPERTY =>
		return "Property";
	case symbol_kind::FIELD =>
		return "Field";
	case symbol_kind::CONSTRUCTOR =>
		return "Constructor";
	case symbol_kind::ENUM =>
		return "Enum";
	case symbol_kind::INTERFACE =>
		return "Interface";
	case symbol_kind::FUNCTION =>
		return "Function";
	case symbol_kind::VARIABLE =>
		return "Variable";
	case symbol_kind::CONSTANT =>
		return "Constant";
	case symbol_kind::STRING =>
		return "String";
	case symbol_kind::NUMBER =>
		return "Number";
	case symbol_kind::BOOLEAN =>
		return "Boolean";
	case symbol_kind::ARRAY =>
		return "Array";
	case symbol_kind::OBJECT =>
		return "Object";
	case symbol_kind::KEY =>
		return "Key";
	case symbol_kind::NULL =>
		return "Null";
	case symbol_kind::ENUM_MEMBER =>
		return "Enum Member";
	case symbol_kind::STRUCT =>
		return "Struct";
	case symbol_kind::EVENT =>
		return "Event";
	case symbol_kind::OPERATOR =>
		return "Operator";
	case symbol_kind::TYPE_PARAMETER =>
		return "Type Parameter";
	case =>
		return "Symbol";
	};
};

// Diagnostic severity levels.
export type diagnostic_severity = enum uint {
	ERROR = 1,
	WARNING = 2,
	INFORMATION = 3,
	HINT = 4,
};

// Diagnostic message (error, warning, etc.).
export type diagnostic = struct {
	range: range,
	severity: diagnostic_severity,
	message: str,
	source: str,
};

// Parameters for textDocument/publishDiagnostics notification.
export type publish_diagnostics_params = struct {
	uri: str,
	diagnostics: []diagnostic,
};

// Free resources in a diagnostic.
export fn free_diagnostic(d: *diagnostic) void = {
	free(d.message);
	free(d.source);
};

// Free all diagnostics in a slice.
export fn free_diagnostics(diagnostics: []diagnostic) void = {
	for (let d &.. diagnostics) {
		free_diagnostic(d);
	};
	free(diagnostics);
};

// Convert LSP position to Hare lex::location.
// Convert 0-indexed to 1-indexed
// Path and off fields will need to be filled in by caller
export fn lsp_to_hare_position(pos: position) lex::location = {
	return lex::location {
		path = "",
		line = pos.line + 1,
		col = pos.character + 1,
		off = 0,
	};
};

// Parse file:// URI to local filesystem path.
// Returns borrowed string - caller must not free.
export fn uri_to_path(uri: str) (str | invalid_uri) = {
	// TODO: Implement proper URI parsing
	// For now, just strip "file://" prefix
	const prefix = "file://";
	if (len(uri) < len(prefix)) {
		return invalid_uri;
	};
	// Check if string starts with prefix
	if (!strings::hasprefix(uri, prefix)) {
		return invalid_uri;
	};
	// Return substring after "file://"
	return strings::sub(uri, len(prefix), strings::end);
};

// Convert error to human-readable string.
export fn strerror(err: error) str = {
	match (err) {
	case invalid_uri =>
		return "Invalid URI";
	case symbol_not_found =>
		return "Symbol not found";
	case parse_failed =>
		return "Failed to parse file";
	case invalid_header =>
		return "Invalid header";
	case missing_content_length =>
		return "Missing Content-Length header";
	case incomplete_message =>
		return "Incomplete message";
	case invalid_request =>
		return "Invalid request";
	case invalid_params =>
		return "Invalid params";
	case let e: json::error =>
		return json::strerror(e);
	case let e: io::error =>
		return io::strerror(e);
	case let e: net::error =>
		return net::strerror(e);
	case let e: fs::error =>
		return fs::strerror(e);
	case nomem =>
		return "Out of memory";
	};
};
