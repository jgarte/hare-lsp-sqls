// Copyright 2025 Hugo Osvaldo Barrera
// SPDX-License-Identifier: ISC
// List all document symbols (outline).

use encoding::json;
use hare::ast;
use log;
use lsp;
use strings;

// Returns all symbols in a document (for outline view).
export fn handle_document_symbol(cache: *document_cache, uri: str) (json::value | lsp::error) = {
	log::printfln("DocumentSymbol request for {}", uri);

	const ast = get_ast_by_uri(cache, uri)?;
	const content = get_content_by_uri(cache, uri)?;

	let symbols: []json::value = [];

	for (let imp &.. ast.imports) {
		append(symbols, import_to_symbol(imp, content)?)?;
	};

	for (let decl &.. ast.decls) {
		match (decl.decl) {
		case let f: ast::decl_func =>
			match (func_to_symbol(&f, decl, content)?) {
			case let sym: json::value =>
				append(symbols, sym)?;
			case void =>
				void;
			};
		case let c: []ast::decl_const =>
			for (let item &.. c) {
				match (const_to_symbol(item, decl, content)?) {
				case let sym: json::value =>
					append(symbols, sym)?;
				case void =>
					void;
				};
			};
		case let g: []ast::decl_global =>
			for (let item &.. g) {
				match (global_to_symbol(item, decl, content)?) {
				case let sym: json::value =>
					append(symbols, sym)?;
				case void =>
					void;
				};
			};
		case let t: []ast::decl_type =>
			for (let item &.. t) {
				match (type_to_symbol(item, decl, content)?) {
				case let sym: json::value =>
					append(symbols, sym)?;
				case void =>
					void;
				};
			};
		case ast::assert_expr =>
			void;
		};
	};

	return symbols: json::value;
};

// Convert import to DocumentSymbol JSON.
fn import_to_symbol(imp: *ast::import, content: []u8) (json::value | lsp::error) = {
	const import_name = get_import_name(imp);
	const pos = hare_loc_to_lsp_pos(imp.start, content)?;
	const end_pos = hare_loc_to_lsp_pos(imp.end, content)?;

	return build_symbol_json(
		import_name,
		lsp::symbol_kind::MODULE,
		pos, end_pos,
		pos, end_pos,
	)?;
};

// Convert function to DocumentSymbol JSON with children (params and locals).
fn func_to_symbol(f: *ast::decl_func, decl: *ast::decl, content: []u8) (json::value | void | lsp::error) = {
	if (len(f.ident) == 0) {
		return;
	};
	const name = f.ident[len(f.ident) - 1];
	const start_pos = hare_loc_to_lsp_pos(decl.start, content)?;
	const end_pos = hare_loc_to_lsp_pos(decl.end, content)?;

	let children: []json::value = [];

	collect_params(f.prototype, content, &children)?;

	match (f.body) {
	case let body: *ast::expr =>
		collect_expr_symbols(body, content, &children)?;
	case null =>
		void;
	};

	return build_symbol_with_children(
		name,
		lsp::symbol_kind::FUNCTION,
		start_pos, end_pos,
		start_pos, start_pos,
		children,
	)?;
};

// Collect function parameters as symbols.
fn collect_params(proto: *ast::_type, content: []u8, children: *[]json::value) (void | lsp::error) = {
	match (proto.repr) {
	case let f: ast::func_type =>
		for (let param &.. f.params) {
			if (len(param.name) == 0) {
				continue;
			};
			const pos = hare_loc_to_lsp_pos(param.loc, content)?;
			let sym = build_symbol_json(
				param.name,
				lsp::symbol_kind::VARIABLE,
				pos, pos,
				pos, pos,
			)?;
			append(children, sym)?;
		};
	case =>
		void;
	};
};

// Recursively collect symbols from expressions.
fn collect_expr_symbols(expr: *ast::expr, content: []u8, children: *[]json::value) (void | lsp::error) = {
	match (expr.expr) {
	case let be: ast::binding_expr =>
		for (let binding &.. be.bindings) {
			collect_binding_symbols(binding, be.kind, content, children)?;
		};
	case let ce: ast::compound_expr =>
		for (let e .. ce.exprs) {
			collect_expr_symbols(e, content, children)?;
		};
	case let fe: ast::for_expr =>
		match (fe.bindings) {
		case let b: *ast::expr =>
			collect_expr_symbols(b, content, children)?;
		case null =>
			void;
		};
		collect_expr_symbols(fe.body, content, children)?;
	case let ie: ast::if_expr =>
		collect_expr_symbols(ie.tbranch, content, children)?;
		match (ie.fbranch) {
		case let fb: *ast::expr =>
			collect_expr_symbols(fb, content, children)?;
		case null =>
			void;
		};
	case let me: ast::match_expr =>
		for (let c &.. me.cases) {
			if (len(c.name) > 0) {
				match (c._type) {
				case let t: *ast::_type =>
					const pos = hare_loc_to_lsp_pos(t.start, content)?;
					let sym = build_symbol_json(
						c.name,
						lsp::symbol_kind::VARIABLE,
						pos, pos,
						pos, pos,
					)?;
					append(children, sym)?;
				case null =>
					void;
				};
			};
			for (let e .. c.exprs) {
				collect_expr_symbols(e, content, children)?;
			};
		};
	case let se: ast::switch_expr =>
		for (let c &.. se.cases) {
			for (let e .. c.exprs) {
				collect_expr_symbols(e, content, children)?;
			};
		};
	case =>
		void;
	};
};

// Collect symbols from a binding (handles simple and tuple unpacking).
fn collect_binding_symbols(
	b: *ast::binding,
	kind: ast::binding_kind,
	content: []u8,
	children: *[]json::value,
) (void | lsp::error) = {
	const sym_kind = switch (kind) {
	case ast::binding_kind::CONST =>
		yield lsp::symbol_kind::CONSTANT;
	case ast::binding_kind::LET =>
		yield lsp::symbol_kind::VARIABLE;
	case ast::binding_kind::DEF =>
		yield lsp::symbol_kind::CONSTANT;
	};

	match (b.name) {
	case let binding_name: str =>
		const pos = hare_loc_to_lsp_pos(b.init.start, content)?;
		let sym = build_symbol_json(
			binding_name,
			sym_kind,
			pos, pos,
			pos, pos,
		)?;
		append(children, sym)?;
	case let unpack: ast::binding_unpack =>
		// Tuple unpacking: let (a, b) = ...
		const pos = hare_loc_to_lsp_pos(b.init.start, content)?;
		for (let elem .. unpack) {
			match (elem) {
			case let s: str =>
				let sym = build_symbol_json(
					s,
					sym_kind,
					pos, pos,
					pos, pos,
				)?;
				append(children, sym)?;
			case void =>
				void; // Underscore placeholder?
			};
		};
	};
};

// Convert constant to DocumentSymbol JSON.
fn const_to_symbol(c: *ast::decl_const, decl: *ast::decl, content: []u8) (json::value | void | lsp::error) = {
	if (len(c.ident) == 0) {
		return;
	};
	const name = c.ident[len(c.ident) - 1];
	const start_pos = hare_loc_to_lsp_pos(decl.start, content)?;
	const end_pos = hare_loc_to_lsp_pos(decl.end, content)?;

	return build_symbol_json(
		name,
		lsp::symbol_kind::CONSTANT,
		start_pos, end_pos,
		start_pos, start_pos,
	)?;
};

// Convert global to DocumentSymbol JSON.
fn global_to_symbol(g: *ast::decl_global, decl: *ast::decl, content: []u8) (json::value | void | lsp::error) = {
	if (len(g.ident) == 0) {
		return;
	};
	const name = g.ident[len(g.ident) - 1];
	const start_pos = hare_loc_to_lsp_pos(decl.start, content)?;
	const end_pos = hare_loc_to_lsp_pos(decl.end, content)?;

	const kind = if (g.is_const) lsp::symbol_kind::CONSTANT
		else lsp::symbol_kind::VARIABLE;

	return build_symbol_json(
		name,
		kind,
		start_pos, end_pos,
		start_pos, start_pos,
	)?;
};

// Convert type to DocumentSymbol JSON.
fn type_to_symbol(t: *ast::decl_type, decl: *ast::decl, content: []u8) (json::value | void | lsp::error) = {
	if (len(t.ident) == 0) {
		return;
	};
	const name = t.ident[len(t.ident) - 1];
	const start_pos = hare_loc_to_lsp_pos(decl.start, content)?;
	const end_pos = hare_loc_to_lsp_pos(decl.end, content)?;

	// Determine symbol kind based on type.
	const kind = get_type_symbol_kind(t._type);

	return build_symbol_json(
		name,
		kind,
		start_pos, end_pos,
		start_pos, start_pos,
	)?;
};

// Determine the appropriate symbol kind for a type declaration.
fn get_type_symbol_kind(t: *ast::_type) lsp::symbol_kind = {
	match (t.repr) {
	case ast::struct_type =>
		return lsp::symbol_kind::STRUCT;
	case ast::enum_type =>
		return lsp::symbol_kind::ENUM;
	case ast::func_type =>
		return lsp::symbol_kind::FUNCTION;
	case =>
		return lsp::symbol_kind::STRUCT;  // Default for type aliases.
	};
};

// Build a DocumentSymbol JSON object.
fn build_symbol_json(
	name: str,
	kind: lsp::symbol_kind,
	range_start: lsp::position,
	range_end: lsp::position,
	sel_start: lsp::position,
	sel_end: lsp::position,
) (json::value | lsp::error) = {
	let obj = json::newobject();

	json::put(&obj, "name", strings::dup(name)?)?;
	json::put(&obj, "kind", (kind: uint): f64)?;

	let range_obj = json::newobject();
	let start_obj = json::newobject();
	json::put(&start_obj, "line", range_start.line: f64)?;
	json::put(&start_obj, "character", range_start.character: f64)?;
	json::put(&range_obj, "start", start_obj)?;

	let end_obj = json::newobject();
	json::put(&end_obj, "line", range_end.line: f64)?;
	json::put(&end_obj, "character", range_end.character: f64)?;
	json::put(&range_obj, "end", end_obj)?;

	json::put(&obj, "range", range_obj)?;

	let sel_range_obj = json::newobject();
	let sel_start_obj = json::newobject();
	json::put(&sel_start_obj, "line", sel_start.line: f64)?;
	json::put(&sel_start_obj, "character", sel_start.character: f64)?;
	json::put(&sel_range_obj, "start", sel_start_obj)?;

	let sel_end_obj = json::newobject();
	json::put(&sel_end_obj, "line", sel_end.line: f64)?;
	json::put(&sel_end_obj, "character", sel_end.character: f64)?;
	json::put(&sel_range_obj, "end", sel_end_obj)?;

	json::put(&obj, "selectionRange", sel_range_obj)?;

	return obj;
};

// Build a DocumentSymbol JSON object with children.
fn build_symbol_with_children(
	name: str,
	kind: lsp::symbol_kind,
	range_start: lsp::position,
	range_end: lsp::position,
	sel_start: lsp::position,
	sel_end: lsp::position,
	children: []json::value,
) (json::value | lsp::error) = {
	let obj = json::newobject();

	json::put(&obj, "name", strings::dup(name)?)?;
	json::put(&obj, "kind", (kind: uint): f64)?;

	let range_obj = json::newobject();
	let start_obj = json::newobject();
	json::put(&start_obj, "line", range_start.line: f64)?;
	json::put(&start_obj, "character", range_start.character: f64)?;
	json::put(&range_obj, "start", start_obj)?;

	let end_obj = json::newobject();
	json::put(&end_obj, "line", range_end.line: f64)?;
	json::put(&end_obj, "character", range_end.character: f64)?;
	json::put(&range_obj, "end", end_obj)?;

	json::put(&obj, "range", range_obj)?;

	let sel_range_obj = json::newobject();
	let sel_start_obj = json::newobject();
	json::put(&sel_start_obj, "line", sel_start.line: f64)?;
	json::put(&sel_start_obj, "character", sel_start.character: f64)?;
	json::put(&sel_range_obj, "start", sel_start_obj)?;

	let sel_end_obj = json::newobject();
	json::put(&sel_end_obj, "line", sel_end.line: f64)?;
	json::put(&sel_end_obj, "character", sel_end.character: f64)?;
	json::put(&sel_range_obj, "end", sel_end_obj)?;

	json::put(&obj, "selectionRange", sel_range_obj)?;

	if (len(children) > 0) {
		json::put(&obj, "children", children: json::value)?;
	};

	return obj;
};
