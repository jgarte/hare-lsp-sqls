// Copyright 2025 Hugo Osvaldo Barrera
// SPDX-License-Identifier: ISC
// Single-pass targeted AST walking for symbol resolution.
//
// Targeted walk that only descends into scopes containing the cursor position.

use hare::ast;
use hare::lex;
use lsp;
use memio;
use strings;

// Find a symbol in an AST. Returns full symbol info (location, type_info, docs).
export fn find_in_ast(
	ast: *ast::subunit,
	name: str,
	cursor_pos: (lsp::position | void),
	uri: str,
	content: []u8,
	exported_only: bool,
) (lsp::symbol | void | lsp::error) = {
	let best: (lsp::symbol | void) = void;

	if (!exported_only) {
		for (let imp &.. ast.imports) {
			best = check_import(imp, name, uri, content, best)?;
		};
	};

	for (let decl &.. ast.decls) {
		if (exported_only && !decl.exported) {
			continue;
		};

		match (decl.decl) {
		case let f: ast::decl_func =>
			best = check_func(&f, decl, name, uri, content, best)?;
			match (cursor_pos) {
			case let pos: lsp::position =>
				// If cursor is inside this function, walk its body.
				if (func_contains(&f, pos, content)?) {
					best = walk_function(&f, name, pos, uri, content, best)?;
				};
			case void =>
				void;
			};
		case let c: []ast::decl_const =>
			for (let item &.. c) {
				best = check_const(item, decl, name, uri, content, best)?;
			};
		case let g: []ast::decl_global =>
			for (let item &.. g) {
				best = check_global(item, decl, name, uri, content, best)?;
			};
		case let t: []ast::decl_type =>
			for (let item &.. t) {
				best = check_type(item, decl, name, uri, content, best)?;
			};
		case ast::assert_expr =>
			void;
		};
	};

	return best;
};

// Free a symbol returned by find_in_ast.
export fn free_symbol(s: *lsp::symbol) void = {
	free(s.name);
	free(s.location.uri);
	free(s.type_info);
	free(s.docs);
};

// Check if cursor is inside a function body.
fn func_contains(f: *ast::decl_func, cursor_pos: lsp::position, content: []u8) (bool | lsp::error) = {
	match (f.body) {
	case let body: *ast::expr =>
		return expr_contains(body, cursor_pos, content)?;
	case null =>
		return false;
	};
};

// Check if cursor is inside an expression's range.
fn expr_contains(expr: *ast::expr, cursor_pos: lsp::position, content: []u8) (bool | lsp::error) = {
	const start = hare_loc_to_lsp_pos(expr.start, content)?;
	const end = hare_loc_to_lsp_pos(expr.end, content)?;
	return pos_in_range(cursor_pos, start, end);
};

// Check if position is within [start, end].
fn pos_in_range(pos: lsp::position, start: lsp::position, end: lsp::position) bool = {
	if (pos.line < start.line || pos.line > end.line) {
		return false;
	};
	if (pos.line == start.line && pos.character < start.character) {
		return false;
	};
	if (pos.line == end.line && pos.character > end.character) {
		return false;
	};
	return true;
};

// Check if position is before or on same line as another position.
// For bindings, we consider them visible if declared on or before the cursor line.
fn pos_before_or_same_line(a: lsp::position, b: lsp::position) bool = {
	return a.line <= b.line;
};

// Walk function for hover info.
fn walk_function(
	f: *ast::decl_func,
	name: str,
	cursor_pos: lsp::position,
	uri: str,
	content: []u8,
	best: (lsp::symbol | void),
) (lsp::symbol | void | lsp::error) = {
	let result = check_params(f.prototype, name, uri, content, best)?;

	match (f.body) {
	case let body: *ast::expr =>
		result = walk_expr(body, name, cursor_pos, uri, content, result)?;
	case null =>
		void;
	};

	return result;
};

// Walk expression for hover info.
fn walk_expr(
	expr: *ast::expr,
	name: str,
	cursor_pos: lsp::position,
	uri: str,
	content: []u8,
	best: (lsp::symbol | void),
) (lsp::symbol | void | lsp::error) = {
	let result = best;

	match (expr.expr) {
	case let be: ast::binding_expr =>
		for (let binding &.. be.bindings) {
			result = check_local_binding(binding, be.kind, name, cursor_pos, uri, content, result)?;
		};
	case let ce: ast::compound_expr =>
		for (let e .. ce.exprs) {
			result = walk_expr(e, name, cursor_pos, uri, content, result)?;
		};
	case let fe: ast::for_expr =>
		if (!expr_contains(expr, cursor_pos, content)?) {
			return result;
		};
		match (fe.bindings) {
		case let b: *ast::expr =>
			result = walk_expr(b, name, cursor_pos, uri, content, result)?;
		case null =>
			void;
		};
		result = walk_expr(fe.body, name, cursor_pos, uri, content, result)?;
	case let ie: ast::if_expr =>
		if (expr_contains(ie.tbranch, cursor_pos, content)?) {
			result = walk_expr(ie.tbranch, name, cursor_pos, uri, content, result)?;
		};
		match (ie.fbranch) {
		case let fb: *ast::expr =>
			if (expr_contains(fb, cursor_pos, content)?) {
				result = walk_expr(fb, name, cursor_pos, uri, content, result)?;
			};
		case null =>
			void;
		};
	case let me: ast::match_expr =>
		for (let c &.. me.cases) {
			let cursor_in_case = false;
			for (let e .. c.exprs) {
				if (expr_contains(e, cursor_pos, content)?) {
					cursor_in_case = true;
					result = walk_expr(e, name, cursor_pos, uri, content, result)?;
				};
			};
			if (cursor_in_case) {
				result = check_match_case_binding(c, name, cursor_pos, uri, content, result)?;
			};
		};
	case let se: ast::switch_expr =>
		for (let c &.. se.cases) {
			for (let e .. c.exprs) {
				if (expr_contains(e, cursor_pos, content)?) {
					result = walk_expr(e, name, cursor_pos, uri, content, result)?;
				};
			};
		};
	case =>
		void;
	};

	return result;
};

// Check whether local binding is our target.
fn check_local_binding(
	b: *ast::binding,
	kind: ast::binding_kind,
	name: str,
	cursor_pos: lsp::position,
	uri: str,
	content: []u8,
	best: (lsp::symbol | void),
) (lsp::symbol | void | lsp::error) = {
	match (b.name) {
	case let binding_name: str =>
		return check_simple_binding(b, kind, binding_name, name, cursor_pos, uri, content, best)?;
	case let unpack: ast::binding_unpack =>
		return check_unpack_binding(b, kind, unpack, name, cursor_pos, uri, content, best)?;
	};
};

// Check a simple (non-unpacking) binding.
fn check_simple_binding(
	b: *ast::binding,
	kind: ast::binding_kind,
	binding_name: str,
	name: str,
	cursor_pos: lsp::position,
	uri: str,
	content: []u8,
	best: (lsp::symbol | void),
) (lsp::symbol | void | lsp::error) = {
	if (binding_name != name) {
		return best;
	};

	const binding_pos = hare_loc_to_lsp_pos(b.init.start, content)?;
	if (!pos_before_or_same_line(binding_pos, cursor_pos)) {
		return best;
	};

	match (best) {
	case let s: lsp::symbol =>
		free_symbol(&s);
	case void =>
		void;
	};

	const type_info = match (b._type) {
	case let t: *ast::_type =>
		yield type_to_string(t);
	case null =>
		yield strings::dup("<inferred>")!;
	};

	const sym_kind = switch (kind) {
	case ast::binding_kind::CONST =>
		yield lsp::symbol_kind::CONSTANT;
	case ast::binding_kind::LET =>
		yield lsp::symbol_kind::VARIABLE;
	case ast::binding_kind::DEF =>
		yield lsp::symbol_kind::CONSTANT;
	};

	return lsp::symbol {
		name = strings::dup(binding_name)!,
		kind = sym_kind,
		location = lsp::location {
			uri = strings::dup(uri)!,
			range = lsp::range {
				start = binding_pos,
				end = binding_pos,
			},
		},
		type_info = type_info,
		docs = strings::dup("")!,
	};
};

// Check a tuple unpacking binding (e.g., let (a, b) = ...).
fn check_unpack_binding(
	b: *ast::binding,
	kind: ast::binding_kind,
	unpack: ast::binding_unpack,
	name: str,
	cursor_pos: lsp::position,
	uri: str,
	content: []u8,
	best: (lsp::symbol | void),
) (lsp::symbol | void | lsp::error) = {
	let found = false;
	for (let elem .. unpack) {
		match (elem) {
		case let s: str =>
			if (s == name) {
				found = true;
				break;
			};
		case void =>
			// Underscore placeholder?
			void;
		};
	};

	if (!found) {
		return best;
	};

	const binding_pos = hare_loc_to_lsp_pos(b.init.start, content)?;
	if (!pos_before_or_same_line(binding_pos, cursor_pos)) {
		return best;
	};

	match (best) {
	case let s: lsp::symbol =>
		free_symbol(&s);
	case void =>
		void;
	};

	const type_info = match (b._type) {
	case let t: *ast::_type =>
		yield type_to_string(t);
	case null =>
		yield strings::dup("<unpacked>")!;
	};

	const sym_kind = switch (kind) {
	case ast::binding_kind::CONST =>
		yield lsp::symbol_kind::CONSTANT;
	case ast::binding_kind::LET =>
		yield lsp::symbol_kind::VARIABLE;
	case ast::binding_kind::DEF =>
		yield lsp::symbol_kind::CONSTANT;
	};

	return lsp::symbol {
		name = strings::dup(name)!,
		kind = sym_kind,
		location = lsp::location {
			uri = strings::dup(uri)!,
			range = lsp::range {
				start = binding_pos,
				end = binding_pos,
			},
		},
		type_info = type_info,
		docs = strings::dup("")!,
	};
};

// Check whether a match case binding is the target (e.g., case let n: int =>).
fn check_match_case_binding(
	c: *ast::match_case,
	name: str,
	cursor_pos: lsp::position,
	uri: str,
	content: []u8,
	best: (lsp::symbol | void),
) (lsp::symbol | void | lsp::error) = {
	if (len(c.name) == 0) {
		// No binding.
		return best;
	};

	if (c.name != name) {
		return best;
	};

	const t = match (c._type) {
	case let t: *ast::_type =>
		yield t;
	case null =>
		// Default case.
		return best;
	};
	const binding_pos = hare_loc_to_lsp_pos(t.start, content)?;

	match (best) {
	case let s: lsp::symbol =>
		free_symbol(&s);
	case void =>
		void;
	};

	return lsp::symbol {
		name = strings::dup(name)!,
		kind = lsp::symbol_kind::VARIABLE,
		location = lsp::location {
			uri = strings::dup(uri)!,
			range = lsp::range {
				start = binding_pos,
				end = binding_pos,
			},
		},
		type_info = type_to_string(t),
		docs = strings::dup("")!,
	};
};

// Check whether params is our target.
fn check_params(
	proto: *ast::_type,
	name: str,
	uri: str,
	content: []u8,
	best: (lsp::symbol | void),
) (lsp::symbol | void | lsp::error) = {
	match (proto.repr) {
	case let f: ast::func_type =>
		for (let param &.. f.params) {
			if (param.name == name) {
				const pos = hare_loc_to_lsp_pos(param.loc, content)?;
				match (best) {
				case let s: lsp::symbol =>
					free_symbol(&s);
				case void =>
					void;
				};
				return lsp::symbol {
					name = strings::dup(name)!,
					kind = lsp::symbol_kind::VARIABLE,
					location = lsp::location {
						uri = strings::dup(uri)!,
						range = lsp::range {
							start = pos,
							end = pos,
						},
					},
					type_info = type_to_string(param._type),
					docs = strings::dup("")!,
				};
			};
		};
	case =>
		void;
	};
	return best;
};

// Check whether import is our target.
fn check_import(
	imp: *ast::import,
	name: str,
	uri: str,
	content: []u8,
	best: (lsp::symbol | void),
) (lsp::symbol | void | lsp::error) = {
	const import_name = get_import_name(imp);
	if (import_name != name) {
		return best;
	};

	const pos = hare_loc_to_lsp_pos(imp.start, content)?;

	match (best) {
	case let s: lsp::symbol =>
		free_symbol(&s);
	case void =>
		void;
	};

	// Build full module path for type_info.
	let path_buf = memio::dynamic();
	let first = true;
	for (let ident .. imp.ident) {
		if (!first) {
			memio::concat(&path_buf, "::")!;
		};
		first = false;
		memio::concat(&path_buf, ident)!;
	};

	return lsp::symbol {
		name = strings::dup(import_name)!,
		kind = lsp::symbol_kind::MODULE,
		location = lsp::location {
			uri = strings::dup(uri)!,
			range = lsp::range {
				start = pos,
				end = pos,
			},
		},
		type_info = memio::string(&path_buf)!,
		docs = strings::dup("")!,
	};
};

// Get the visible name of an import (alias or last component).
fn get_import_name(imp: *ast::import) str = {
	match (imp.bindings) {
	case let alias: ast::import_alias =>
		return alias: str;
	case =>
		if (len(imp.ident) > 0) {
			return imp.ident[len(imp.ident) - 1];
		};
		return "";
	};
};

// Check whether function is our target.
fn check_func(
	f: *ast::decl_func,
	decl: *ast::decl,
	name: str,
	uri: str,
	content: []u8,
	best: (lsp::symbol | void),
) (lsp::symbol | void | lsp::error) = {
	if (len(f.ident) == 0 || f.ident[len(f.ident) - 1] != name) {
		return best;
	};

	const pos = hare_loc_to_lsp_pos(decl.start, content)?;

	match (best) {
	case let s: lsp::symbol =>
		free_symbol(&s);
	case void =>
		void;
	};

	return lsp::symbol {
		name = strings::dup(name)!,
		kind = lsp::symbol_kind::FUNCTION,
		location = lsp::location {
			uri = strings::dup(uri)!,
			range = lsp::range {
				start = pos,
				end = pos,
			},
		},
		type_info = type_to_string(f.prototype),
		docs = strings::dup(strings::trim(decl.docs))!,
	};
};

// Check whether constant is our target.
fn check_const(
	c: *ast::decl_const,
	decl: *ast::decl,
	name: str,
	uri: str,
	content: []u8,
	best: (lsp::symbol | void),
) (lsp::symbol | void | lsp::error) = {
	if (len(c.ident) == 0 || c.ident[len(c.ident) - 1] != name) {
		return best;
	};

	const pos = hare_loc_to_lsp_pos(decl.start, content)?;

	match (best) {
	case let s: lsp::symbol =>
		free_symbol(&s);
	case void =>
		void;
	};

	const type_info = match (c._type) {
	case let t: *ast::_type =>
		yield type_to_string(t);
	case null =>
		yield strings::dup("<inferred>")!;
	};

	return lsp::symbol {
		name = strings::dup(name)!,
		kind = lsp::symbol_kind::CONSTANT,
		location = lsp::location {
			uri = strings::dup(uri)!,
			range = lsp::range {
				start = pos,
				end = pos,
			},
		},
		type_info = type_info,
		docs = strings::dup(strings::trim(decl.docs))!,
	};
};

// Check whether global is our target.
fn check_global(
	g: *ast::decl_global,
	decl: *ast::decl,
	name: str,
	uri: str,
	content: []u8,
	best: (lsp::symbol | void),
) (lsp::symbol | void | lsp::error) = {
	if (len(g.ident) == 0 || g.ident[len(g.ident) - 1] != name) {
		return best;
	};

	const pos = hare_loc_to_lsp_pos(decl.start, content)?;

	match (best) {
	case let s: lsp::symbol =>
		free_symbol(&s);
	case void =>
		void;
	};

	const type_info = match (g._type) {
	case let t: *ast::_type =>
		yield type_to_string(t);
	case null =>
		yield strings::dup("<inferred>")!;
	};

	const kind = if (g.is_const) lsp::symbol_kind::CONSTANT
		else lsp::symbol_kind::VARIABLE;

	return lsp::symbol {
		name = strings::dup(name)!,
		kind = kind,
		location = lsp::location {
			uri = strings::dup(uri)!,
			range = lsp::range {
				start = pos,
				end = pos,
			},
		},
		type_info = type_info,
		docs = strings::dup(strings::trim(decl.docs))!,
	};
};

// Check whether type is our target.
fn check_type(
	t: *ast::decl_type,
	decl: *ast::decl,
	name: str,
	uri: str,
	content: []u8,
	best: (lsp::symbol | void),
) (lsp::symbol | void | lsp::error) = {
	if (len(t.ident) == 0 || t.ident[len(t.ident) - 1] != name) {
		return best;
	};

	const pos = hare_loc_to_lsp_pos(decl.start, content)?;

	match (best) {
	case let s: lsp::symbol =>
		free_symbol(&s);
	case void =>
		void;
	};

	return lsp::symbol {
		name = strings::dup(name)!,
		kind = lsp::symbol_kind::STRUCT,
		location = lsp::location {
			uri = strings::dup(uri)!,
			range = lsp::range {
				start = pos,
				end = pos,
			},
		},
		type_info = type_to_string(t._type),
		docs = strings::dup(strings::trim(decl.docs))!,
	};
};
