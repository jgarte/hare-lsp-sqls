// Copyright 2025 Hugo Osvaldo Barrera
// SPDX-License-Identifier: ISC
// Document cache management for open files

use bufio;
use encoding::json;
use hare::ast;
use hare::lex;
use hare::parse;
use io;
use log;
use lsp;
use memio;
use strings;

// Cached document with its content and optionally parsed AST.
export type cached_document = struct {
	uri: str,                     // Heap-allocated document URI.
	content: []u8,                // File content (always up-to-date).
	ast: (*ast::subunit | void),  // Parsed AST, or void if invalidated.
};

// Document cache type.
export type document_cache = []cached_document;

// Find a cached document by URI.
export fn find_document(cache: *document_cache, uri: str) (*cached_document | void) = {
	for (let doc &.. *cache) {
		if (doc.uri == uri) {
			return doc;
		};
	};
	return void;
};

// Add a document and return diagnostic if parsing failed.
// Content is always stored, even on parse error.
export fn add_document(
	cache: *document_cache,
	uri: str,
	content: []u8,
) (lsp::diagnostic | void | lsp::error) = {
	const doc = match (find_document(cache, uri)) {
	case let doc: *cached_document =>
		// Update existing document. Should not happen.
		free(doc.content);
		doc.content = content;
		invalidate_ast(doc);
		yield doc;
	case void =>
		const doc = cached_document {
			uri = strings::dup(uri)?,
			content = content,
			ast = void,
		};
		append(cache, doc)?;
		yield doc;
	};

	return parse_document(&cache[len(*cache) - 1]);
};

// Update document content, reparse, and return diagnostic if parsing failed.
export fn update_document(
	cache: *document_cache,
	uri: str,
	content: []u8,
) (lsp::diagnostic | void | lsp::error) = {
	const doc = match (find_document(cache, uri)) {
	case let d: *cached_document =>
		yield d;
	case void =>
		// Document not open. Should not happen.
		return add_document(cache, uri, content);
	};

	free(doc.content);
	doc.content = content;
	invalidate_ast(doc);
	return parse_document(doc);
};

// Remove a document from the cache.
export fn remove_document(cache: *document_cache, uri: str) void = {
	for (let i = 0z; i < len(*cache); i += 1) {
		if (cache[i].uri == uri) {
			free_document(&cache[i]);
			delete(cache[i]);
			return;
		};
	};
};

// Get the AST for a document by URI, parsing if necessary.
export fn get_ast_by_uri(cache: *document_cache, uri: str) (*ast::subunit | lsp::error) = {
	const doc = match (find_document(cache, uri)) {
	case let d: *cached_document =>
		yield d;
	case void =>
		log::printfln("Document not found in cache: {}", uri);
		return lsp::parse_failed;
	};

	match (doc.ast) {
	case let ast: *ast::subunit =>
		return ast;
	case void =>
		// Parse on demand, discard parse errors.
		match (parse_content(doc.uri, doc.content)) {
		case let ast: *ast::subunit =>
			doc.ast = ast;
			return ast;
		case parse::error =>
			return lsp::parse_failed;
		case let err: lsp::error =>
			return err;
		};
	};
};

// Get the content for a document by URI.
export fn get_content_by_uri(cache: *document_cache, uri: str) ([]u8 | lsp::error) = {
	const doc = match (find_document(cache, uri)) {
	case let d: *cached_document =>
		yield d;
	case void =>
		log::printfln("Document not found in cache: {}", uri);
		return lsp::parse_failed;
	};

	return doc.content;
};

// Invalidate a document's AST.
fn invalidate_ast(doc: *cached_document) void = {
	match (doc.ast) {
	case let ast: *ast::subunit =>
		ast::subunit_finish(*ast);
		free(ast);
	case void =>
		void;
	};
	doc.ast = void;
};

// Parse a document and return diagnostic on failure, or success otherwise.
fn parse_document(doc: *cached_document) (lsp::diagnostic | void | lsp::error) = {
	match (parse_content(doc.uri, doc.content)) {
	case let ast: *ast::subunit =>
		doc.ast = ast;
		return;
	case let err: parse::error =>
		return parse_error_to_diagnostic(err, doc.content);
	case let err: lsp::error =>
		return err;
	};
};

// Parse content into an AST.
fn parse_content(uri: str, content: []u8) (*ast::subunit | parse::error | lsp::error) = {
	const path = lsp::uri_to_path(uri)?;

	let stream = memio::fixed(content);
	let scanner = bufio::newscanner(&stream);
	defer bufio::finish(&scanner);

	let lexer = lex::init(&scanner, path, lex::flag::COMMENTS);

	const subunit = match (parse::subunit(&lexer)) {
	case let s: ast::subunit =>
		yield s;
	case let err: parse::error =>
		log::printfln("Parse error: {}", parse::strerror(err));
		return err;
	};

	// Allocate on heap so we can store a pointer.
	const ast_ptr = match (alloc(subunit)) {
	case let p: *ast::subunit =>
		yield p;
	case nomem =>
		return nomem: lsp::error;
	};
	return ast_ptr;
};

// Free all resources associated with a document.
fn free_document(doc: *cached_document) void = {
	free(doc.uri);
	free(doc.content);
	invalidate_ast(doc);
};

// Re-parse a document and return diagnostic if parsing failed.
export fn reparse_document(
	cache: *document_cache,
	uri: str,
) (lsp::diagnostic | void | lsp::error) = {
	const doc = match (find_document(cache, uri)) {
	case let d: *cached_document =>
		yield d;
	case void =>
		log::printfln("Document not found in cache: {}", uri);
		return lsp::parse_failed;
	};

	invalidate_ast(doc);
	return parse_document(doc);
};

// Free all documents in the cache.
export fn free_cache(cache: *document_cache) void = {
	for (let doc &.. *cache) {
		free_document(doc);
	};
	free(*cache);
};
