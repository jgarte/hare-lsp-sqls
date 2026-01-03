// Copyright 2025 Hugo Osvaldo Barrera
// SPDX-License-Identifier: ISC
// Publish diagnostics on parse errors.

use encoding::json;
use fmt;
use hare::lex;
use hare::parse;
use io;
use lsp;
use strings;

// Convert a parse error to an LSP diagnostic.
// Returns void for internal errors.
export fn parse_error_to_diagnostic(err: parse::error, content: []u8) (lsp::diagnostic | void | lsp::error) = {
	const lex_err = err: lex::error;
	match (lex_err) {
	case let syn: lex::syntax =>
		const loc = syn.0;
		const message = syn.1;

		const start_pos = hare_loc_to_lsp_pos(loc, content)?;

		// Parse error only has start location; use zero-width range.
		return lsp::diagnostic {
			range = lsp::range {
				start = start_pos,
				end = start_pos,
			},
			severity = lsp::diagnostic_severity::ERROR,
			message = strings::dup(message)!,
			source = strings::dup("hare")!,
		};
	case io::error =>
		// XXX: should not happen?
		return void;
	};
};

// Publish diagnostics for a document.
export fn publish_diagnostics(
	stream: io::handle,
	diag: *doc_diagnostics,
) (void | lsp::error) = {
	let params = diagnostics_to_json(diag.uri, diag.diagnostics)?;
	lsp::send_notification(stream, "textDocument/publishDiagnostics", params)?;
};

// Convert diagnostics to JSON params for publishDiagnostics notification.
fn diagnostics_to_json(uri: str, diagnostics: []lsp::diagnostic) (json::value | lsp::error) = {
	let params = json::newobject();
	json::put(&params, "uri", strings::dup(uri)?)?;

	let diag_array: []json::value = [];
	for (let d &.. diagnostics) {
		let diag_obj = json::newobject();

		let range_obj = json::newobject();
		let start_obj = json::newobject();
		json::put(&start_obj, "line", d.range.start.line: f64)?;
		json::put(&start_obj, "character", d.range.start.character: f64)?;
		json::put(&range_obj, "start", start_obj)?;

		let end_obj = json::newobject();
		json::put(&end_obj, "line", d.range.end.line: f64)?;
		json::put(&end_obj, "character", d.range.end.character: f64)?;
		json::put(&range_obj, "end", end_obj)?;

		json::put(&diag_obj, "range", range_obj)?;

		json::put(&diag_obj, "severity", (d.severity: uint): f64)?;

		json::put(&diag_obj, "message", strings::dup(d.message)?)?;

		json::put(&diag_obj, "source", strings::dup(d.source)?)?;

		append(diag_array, diag_obj)?;
	};

	json::put(&params, "diagnostics", diag_array)?;
	return params;
};
