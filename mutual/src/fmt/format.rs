//! Translates a lossless Mutual CST (`SyntaxNode`) into a layout `Doc`.

use crate::fmt::doc::Doc;
use syntax::{SyntaxElement, SyntaxKind, SyntaxKind::*, SyntaxNode, SyntaxToken};

struct Comment {
    blank_before: bool,
    text: String,
}

struct SeqItem {
    leading: Vec<Comment>,
    blank_before: bool,
    node: SyntaxNode,
    trailing: Option<String>,
    has_semi: bool,
}

struct Sequence {
    open_comment: Option<String>,
    items: Vec<SeqItem>,
    dangling: Vec<Comment>,
}

impl Sequence {
    fn is_empty(&self) -> bool {
        self.items.is_empty() && self.open_comment.is_none() && self.dangling.is_empty()
    }

    fn has_comments(&self) -> bool {
        self.open_comment.is_some()
            || !self.dangling.is_empty()
            || self
                .items
                .iter()
                .any(|it| !it.leading.is_empty() || it.trailing.is_some())
    }
}

fn extract_sequence(
    parent: &SyntaxNode,
    open: Option<SyntaxKind>,
    close: Option<SyntaxKind>,
) -> Sequence {
    let mut elements = parent.children_with_tokens();
    if let Some(open_kind) = open {
        for el in elements.by_ref() {
            if matches!(el, SyntaxElement::Token(t) if t.kind() == open_kind) {
                break;
            }
        }
    }

    let (mut open_comment, mut items, mut pending) = (None, Vec::<SeqItem>::new(), Vec::new());
    let (mut seen_nl, mut newlines) = (open.is_none(), 0usize);

    for el in elements {
        if matches!(&el, SyntaxElement::Token(t) if Some(t.kind()) == close || t.kind() == EOF) {
            break;
        }
        match el {
            SyntaxElement::Token(t) => match t.kind() {
                NEWLINE => {
                    seen_nl = true;
                    newlines += 1;
                }
                COMMENT => {
                    let text = t.text().trim_end().to_owned();
                    let slot = if !seen_nl {
                        items
                            .last_mut()
                            .map_or(&mut open_comment, |it| &mut it.trailing)
                    } else {
                        &mut None
                    };
                    if !seen_nl && slot.is_none() {
                        *slot = Some(text);
                    } else {
                        let blank_before =
                            seen_nl && newlines >= 2 && (!items.is_empty() || !pending.is_empty());
                        pending.push(Comment { blank_before, text });
                        newlines = 0;
                    }
                }
                SEMI => {
                    if let Some(last) = items.last_mut() {
                        last.has_semi = true;
                    }
                }
                _ => {}
            },
            SyntaxElement::Node(node) => {
                let blank_before = newlines >= 2 && (!items.is_empty() || !pending.is_empty());
                items.push(SeqItem {
                    leading: std::mem::take(&mut pending),
                    blank_before,
                    node,
                    trailing: None,
                    has_semi: false,
                });
                seen_nl = false;
                newlines = 0;
            }
        }
    }
    Sequence {
        open_comment,
        items,
        dangling: pending,
    }
}

fn direct_comments(node: &SyntaxNode) -> Vec<String> {
    node.children_with_tokens()
        .filter_map(SyntaxElement::into_token)
        .filter(|t| t.kind() == COMMENT)
        .map(|t| t.text().trim_end().to_owned())
        .collect()
}

fn non_trivia_tokens(node: &SyntaxNode) -> impl Iterator<Item = SyntaxToken> {
    node.children_with_tokens()
        .filter_map(SyntaxElement::into_token)
        .filter(|t| !t.kind().is_trivia())
}

fn has_token(node: &SyntaxNode, kind: SyntaxKind) -> bool {
    non_trivia_tokens(node).any(|t| t.kind() == kind)
}

fn line_break(blank: bool) -> Doc {
    if blank {
        return Doc::blank_line()
    }
    Doc::HardLine
}

fn push_comments(parts: &mut Vec<Doc>, comments: &[Comment], sep_first: bool) {
    for (i, c) in comments.iter().enumerate() {
        if i > 0 || sep_first {
            parts.push(line_break(c.blank_before));
        }
        parts.push(Doc::text(c.text.clone()));
    }
}

fn push_trailing(parts: &mut Vec<Doc>, comment: &Option<String>) {
    if let Some(c) = comment {
        parts.push(Doc::text(format!(" {c}")));
    }
}

fn push_item_with_comments(parts: &mut Vec<Doc>, item: &SeqItem, suffix: Doc) {
    if !item.leading.is_empty() {
        push_comments(parts, &item.leading, false);
        parts.push(line_break(item.blank_before));
    }
    parts.push(format_node(&item.node));
    parts.push(suffix);
    push_trailing(parts, &item.trailing);
}

fn inner_item_kind(node: &SyntaxNode) -> (SyntaxKind, bool) {
    let target = if node.kind() == PUB_ITEM {
        node.first_child().unwrap_or_else(|| node.clone())
    } else {
        node.clone()
    };
    (
        target.kind(),
        target.kind() == FN_DEF && target.children().any(|c| c.kind() == BLOCK),
    )
}

fn needs_blank_between_items(prev: &SyntaxNode, next: &SyntaxNode, had_blank: bool) -> bool {
    match (inner_item_kind(prev), inner_item_kind(next)) {
        ((IMPORT, _), (IMPORT, _)) | ((FN_DEF, false), (FN_DEF, false)) => had_blank,
        _ => true,
    }
}

fn format_vertical_seq(
    seq: &Sequence,
    leading_break: bool,
    blank_between: impl Fn(&SyntaxNode, &SyntaxNode, bool) -> bool,
    suffix: impl Fn(usize, usize, &SeqItem) -> &'static str,
) -> Vec<Doc> {
    let mut parts = Vec::new();
    let count = seq.items.len();
    for (i, item) in seq.items.iter().enumerate() {
        if i == 0 {
            if leading_break {
                parts.push(Doc::HardLine);
            }
        } else {
            let had = item
                .leading
                .first()
                .map_or(item.blank_before, |c| c.blank_before);
            parts.push(line_break(blank_between(
                &seq.items[i - 1].node,
                &item.node,
                had,
            )));
        }
        push_item_with_comments(&mut parts, item, Doc::text(suffix(i, count, item)));
    }
    if !seq.dangling.is_empty() {
        if seq.items.is_empty() && leading_break {
            parts.push(Doc::HardLine);
        }
        push_comments(&mut parts, &seq.dangling, !seq.items.is_empty());
    }
    parts
}

fn format_braced(
    node: &SyntaxNode,
    mut header: Vec<Doc>,
    sp: &str,
    blank_between: impl Fn(&SyntaxNode, &SyntaxNode, bool) -> bool,
    suffix: impl Fn(usize, usize, &SeqItem) -> &'static str,
) -> Doc {
    let seq = extract_sequence(node, Some(L_BRACE), Some(R_BRACE));
    if seq.is_empty() {
        header.push(Doc::text(format!("{sp}{{}}")));
        return Doc::concat(header);
    }
    header.push(Doc::text(format!("{sp}{{")));
    push_trailing(&mut header, &seq.open_comment);
    header.push(Doc::indent(Doc::concat(format_vertical_seq(
        &seq,
        true,
        blank_between,
        suffix,
    ))));
    header.push(Doc::HardLine);
    header.push(Doc::text("}"));
    Doc::concat(header)
}

#[derive(Clone, Copy)]
enum Trailing {
    None,
    Standard,
    Tuple,
    Record,
}

fn format_delimited(
    node: &SyntaxNode,
    open: SyntaxKind,
    close: SyntaxKind,
    open_str: &str,
    close_str: &str,
    spaced: bool,
    trailing: Trailing,
) -> Doc {
    let seq = extract_sequence(node, Some(open), Some(close));
    if seq.is_empty() {
        return Doc::text(format!("{open_str}{close_str}"));
    }
    let has_comments = seq.has_comments();
    let outer = || match (has_comments, spaced) {
        (true, _) => Doc::HardLine,
        (false, true) => Doc::Line,
        (false, false) => Doc::SoftLine,
    };

    let mut parts = vec![Doc::text(open_str)];
    push_trailing(&mut parts, &seq.open_comment);
    let mut body = vec![outer()];
    let count = seq.items.len();

    for (i, item) in seq.items.iter().enumerate() {
        if i > 0 {
            let blank = item
                .leading
                .first()
                .map_or(item.blank_before, |c| c.blank_before);
            body.push(if has_comments {
                line_break(blank)
            } else {
                Doc::Line
            });
        }
        let comma = if i + 1 < count || (matches!(trailing, Trailing::Tuple) && count == 1) {
            Doc::text(",")
        } else {
            let allow = match trailing {
                Trailing::None => false,
                Trailing::Standard | Trailing::Tuple => true,
                Trailing::Record => !matches!(item.node.kind(), BASE | REST),
            };
            if !allow {
                Doc::empty()
            } else if has_comments {
                Doc::text(",")
            } else {
                Doc::trailing_comma()
            }
        };
        push_item_with_comments(&mut body, item, comma);
    }
    if !seq.dangling.is_empty() {
        push_comments(&mut body, &seq.dangling, !seq.items.is_empty());
    }
    parts.extend([
        Doc::indent(Doc::concat(body)),
        outer(),
        Doc::text(close_str),
    ]);
    Doc::group(Doc::concat(parts))
}

fn join_nodes(nodes: impl IntoIterator<Item = SyntaxNode>, sep: &str) -> Doc {
    let mut parts = Vec::new();
    for (i, n) in nodes.into_iter().enumerate() {
        if i > 0 {
            parts.push(Doc::text(sep));
        }
        parts.push(format_node(&n));
    }
    Doc::concat(parts)
}

fn prefix_child(prefix: &str, node: &SyntaxNode) -> Doc {
    match node.first_child() {
        Some(c) => Doc::concat(vec![Doc::text(prefix), format_node(&c)]),
        None => Doc::text(prefix.trim_end()),
    }
}

fn children_doc(node: &SyntaxNode, open: &str, seps: &[&str], close: &str) -> Doc {
    let mut parts = vec![Doc::text(open)];
    for (i, c) in node.children().enumerate() {
        if i > 0 {
            if let Some(sep) = seps.get(i - 1) {
                parts.push(Doc::text(*sep));
            }
        }
        parts.push(format_node(&c));
    }
    parts.push(Doc::text(close));
    Doc::concat(parts)
}

/// Formats a `FILE` root node into a `Doc`.
pub(crate) fn format_file(root: &SyntaxNode) -> Doc {
    let seq = extract_sequence(root, None, None);
    let mut parts = format_vertical_seq(&seq, false, needs_blank_between_items, |_, _, _| "");
    if !parts.is_empty() {
        parts.push(Doc::HardLine);
    }
    Doc::concat(parts)
}

/// Formats any CST node into a `Doc`.
pub(crate) fn format_node(node: &SyntaxNode) -> Doc {
    match node.kind() {
        FILE => format_file(node),
        PUB_ITEM => prefix_child("pub ", node),
        IMPORT => prefix_child("import ", node),
        FOR_TYPE => prefix_child("for ", node),
        RET => prefix_child("-> ", node),
        BASE => prefix_child("..", node),
        GUARD => prefix_child("if ", node),
        LOOP => prefix_child("loop ", node),
        UNSAFE => prefix_child("unsafe ", node),
        RETURN => prefix_child("return ", node),
        BREAK => Doc::text("break"),
        CONTINUE => Doc::text("continue"),
        UNIT => Doc::text("()"),
        REST => Doc::text(".."),
        STRUCT => format_type_decl(node, STRUCT_KW, "struct"),
        ENUM => format_type_decl(node, ENUM_KW, "enum"),
        IMPL => format_method_item(node, "impl "),
        TRAIT => format_method_item(node, "trait "),
        FN_DEF => format_fn_def(node),
        GENERICS => format_delimited(node, LT, GT, "<", ">", false, Trailing::Standard),
        PARAMS if !has_token(node, L_PAREN) => node
            .first_child()
            .map_or_else(Doc::empty, |c| format_node(&c)),
        PARAMS => format_delimited(node, L_PAREN, R_PAREN, "(", ")", false, Trailing::Standard),
        PARAM_GROUP => format_param_group(node),
        FROM => Doc::concat(vec![Doc::text("from "), join_nodes(node.children(), ", ")]),
        WHERE => Doc::concat(vec![Doc::text("where "), join_nodes(node.children(), ", ")]),
        USE => Doc::concat(vec![
            Doc::text("use "),
            format_delimited(node, L_PAREN, R_PAREN, "(", ")", false, Trailing::None),
        ]),
        SLOT => {
            let mut ch = node.children();
            ch.next().map_or_else(Doc::empty, |name| {
                Doc::concat(vec![
                    format_node(&name),
                    Doc::text(": "),
                    join_nodes(ch, ", "),
                ])
            })
        }
        CONSTRAINT => children_doc(node, "", &[": "], ""),
        BLOCK => format_braced(
            node,
            Vec::new(),
            "",
            |_, _, b| b,
            |i, n, item| {
                let is_expr = !matches!(
                    item.node.kind(),
                    BIND | MUT_BIND | MUT_DECL | STORE | RETURN | BREAK | CONTINUE
                );
                if i + 1 == n && item.has_semi && is_expr {
                    ";"
                } else {
                    ""
                }
            },
        ),
        BIND => format_bind(node, false),
        MUT_BIND => format_bind(node, true),
        MUT_DECL => children_doc(node, "mut ", &[": "], ""),
        STORE => format_store(node),
        BINARY => format_binary(node),
        PREFIX => format_prefix(node),
        FIELD => children_doc(node, "", &["."], ""),
        TRY => children_doc(node, "", &[], "?"),
        INDEX => children_doc(node, "", &["["], "]"),
        CALL => node.first_child().map_or_else(Doc::empty, |callee| {
            Doc::concat(vec![
                format_node(&callee),
                format_delimited(node, L_PAREN, R_PAREN, "(", ")", false, Trailing::Standard),
            ])
        }),
        SPECIALIZE => node.first_child().map_or_else(Doc::empty, |base| {
            Doc::concat(vec![
                format_node(&base),
                Doc::text("::"),
                format_delimited(node, LT, GT, "<", ">", false, Trailing::Standard),
            ])
        }),
        LAMBDA => format_lambda(node),
        ANNOTATION => children_doc(node, "(", &[": "], ")"),
        GROUP => format_delimited(node, L_PAREN, R_PAREN, "(", ")", false, Trailing::None),
        TUPLE => format_delimited(node, L_PAREN, R_PAREN, "(", ")", false, Trailing::Tuple),
        ARRAY => format_delimited(node, L_BRACK, R_BRACK, "[", "]", false, Trailing::Standard),
        REPEAT | ARRAY_TYPE => children_doc(node, "[", &["; "], "]"),
        RECORD => node.first_child().map_or_else(Doc::empty, |path| {
            Doc::concat(vec![
                format_node(&path),
                Doc::text(" "),
                format_delimited(node, L_BRACE, R_BRACE, "{", "}", true, Trailing::Record),
            ])
        }),
        LET => children_doc(node, "let ", &[" = "], ""),
        IF => children_doc(node, "if ", &[" ", " else "], ""),
        WHILE => children_doc(node, "while ", &[" "], ""),
        FOR => children_doc(node, "for ", &[" in ", " "], ""),
        MATCH => node.first_child().map_or_else(Doc::empty, |scrutinee| {
            format_braced(
                node,
                vec![Doc::text("match "), format_node(&scrutinee)],
                " ",
                |_, _, b| b,
                |_, _, _| "",
            )
        }),
        ARM => format_arm(node),
        ATOM => Doc::text(
            non_trivia_tokens(node)
                .map(|t| t.text().to_owned())
                .collect::<String>(),
        ),
        APPLY => format_apply(node),
        FN_TYPE => children_doc(node, "fn(", &[], ")"),
        DYN_TYPE => children_doc(node, "dyn(", &[], ")"),
        ARROW => children_doc(node, "", &[" -> "], ""),
        MODE => {
            let mode = non_trivia_tokens(node)
                .next()
                .map_or_else(String::new, |t| t.text().to_owned());
            prefix_child(&format!("{mode} "), node)
        }
        FORALL => children_doc(node, "for", &[" "], ""),
        _ => Doc::text(node.text().to_string()),
    }
}

fn format_type_decl(node: &SyntaxNode, kw: SyntaxKind, kw_text: &str) -> Doc {
    let mut header = Vec::new();
    let mut seen_kw = false;
    for el in node.children_with_tokens() {
        match el {
            SyntaxElement::Token(t) if t.kind() == kw => {
                header.push(Doc::text(format!("{kw_text} ")));
                seen_kw = true;
            }
            SyntaxElement::Token(t) if t.kind() == L_BRACE => break,
            SyntaxElement::Node(n) => {
                header.push(format_node(&n));
                if !seen_kw {
                    header.push(Doc::text(" "));
                }
            }
            _ => {}
        }
    }
    format_braced(node, header, " ", |_, _, b| b, |_, _, _| ",")
}

fn format_method_item(node: &SyntaxNode, kw: &str) -> Doc {
    let mut header = vec![Doc::text(kw)];
    for el in node.children_with_tokens() {
        match el {
            SyntaxElement::Token(t) if t.kind() == L_BRACE => break,
            SyntaxElement::Node(n) => {
                if n.kind() == FOR_TYPE {
                    header.push(Doc::text(" "));
                }
                header.push(format_node(&n));
            }
            _ => {}
        }
    }
    format_braced(node, header, " ", needs_blank_between_items, |_, _, _| "")
}

fn format_fn_def(node: &SyntaxNode) -> Doc {
    let mut parts = vec![Doc::text("fn ")];
    for child in node.children() {
        if matches!(child.kind(), RET | FROM | USE | WHERE | BLOCK) {
            parts.push(Doc::text(" "));
        }
        parts.push(format_node(&child));
    }
    Doc::concat(parts)
}

fn format_param_group(node: &SyntaxNode) -> Doc {
    let mut children: Vec<SyntaxNode> = node.children().collect();
    let Some(ty) = children.pop() else {
        return Doc::empty();
    };
    if children.is_empty() {
        return format_node(&ty);
    }
    Doc::concat(vec![
        join_nodes(children, ", "),
        Doc::text(": "),
        format_node(&ty),
    ])
}

fn format_rhs_with_comments(op: &str, val: &SyntaxNode, comments: &[String]) -> Doc {
    if comments.is_empty() {
        return Doc::concat(vec![Doc::text(format!(" {op} ")), format_node(val)]);
    }
    let mut tail = vec![Doc::text(format!(" {op}"))];
    for c in comments {
        tail.extend([Doc::text(format!(" {c}")), Doc::HardLine]);
    }
    tail.push(format_node(val));
    Doc::indent(Doc::concat(tail))
}

fn format_bind(node: &SyntaxNode, mutable: bool) -> Doc {
    let children: Vec<SyntaxNode> = node.children().collect();
    let comments = direct_comments(node);
    let mut parts = if mutable {
        vec![Doc::text("mut ")]
    } else {
        Vec::new()
    };
    match children.as_slice() {
        [pat, val] => parts.extend([
            format_node(pat),
            format_rhs_with_comments("=", val, &comments),
        ]),
        [pat, ty, val] => parts.extend([
            format_node(pat),
            Doc::text(": "),
            format_node(ty),
            format_rhs_with_comments("=", val, &comments),
        ]),
        _ => parts.extend(children.iter().map(format_node)),
    }
    Doc::concat(parts)
}

fn format_store(node: &SyntaxNode) -> Doc {
    let mut ch = node.children();
    let Some(place) = ch.next() else {
        return Doc::empty();
    };
    let op = non_trivia_tokens(node)
        .next()
        .map_or_else(|| ":=".to_owned(), |t| t.text().to_owned());
    let mut parts = vec![format_node(&place)];
    if let Some(val) = ch.next() {
        parts.push(format_rhs_with_comments(&op, &val, &direct_comments(node)));
    }
    Doc::concat(parts)
}

fn flatten_binary(
    node: &SyntaxNode,
    op_kind: SyntaxKind,
    out: &mut Vec<(SyntaxNode, String, Vec<String>)>,
) {
    let mut ch = node.children();
    let (Some(lhs), Some(rhs)) = (ch.next(), ch.next()) else {
        return;
    };
    if lhs.kind() == BINARY
        && non_trivia_tokens(&lhs)
            .next()
            .is_some_and(|t| t.kind() == op_kind)
    {
        flatten_binary(&lhs, op_kind, out);
    } else {
        out.push((lhs, String::new(), Vec::new()));
    }
    let op = non_trivia_tokens(node)
        .next()
        .map_or_else(String::new, |t| t.text().to_owned());
    out.push((rhs, op, direct_comments(node)));
}

fn format_binary(node: &SyntaxNode) -> Doc {
    let Some(op_tok) = non_trivia_tokens(node).next() else {
        return Doc::text(node.text().to_string());
    };
    if op_tok.kind() == DOT_DOT {
        return match node.children().collect::<Vec<_>>().as_slice() {
            [l, r] => Doc::concat(vec![format_node(l), Doc::text(".."), format_node(r)]),
            [l] => Doc::concat(vec![format_node(l), Doc::text("..")]),
            _ => Doc::text(".."),
        };
    }
    let mut chain = Vec::new();
    flatten_binary(node, op_tok.kind(), &mut chain);
    if chain.len() < 2 {
        return Doc::text(node.text().to_string());
    }
    // Keep operators at the end of the line before breaking (required by Mutual's ASI).
    let mut tail = Vec::new();
    for (rhs, op, comments) in &chain[1..] {
        tail.push(Doc::text(format!(" {op}")));
        if comments.is_empty() {
            tail.push(Doc::Line);
        } else {
            for c in comments {
                tail.extend([Doc::text(format!(" {c}")), Doc::HardLine]);
            }
        }
        tail.push(format_node(rhs));
    }
    Doc::group(Doc::concat(vec![
        format_node(&chain[0].0),
        Doc::indent(Doc::concat(tail)),
    ]))
}

fn format_prefix(node: &SyntaxNode) -> Doc {
    let mut parts: Vec<Doc> = non_trivia_tokens(node)
        .map(|t| match t.kind() {
            MUT_KW => Doc::text("mut "),
            OUT_KW => Doc::text("out "),
            _ => Doc::text(t.text().to_owned()),
        })
        .collect();
    if let Some(operand) = node.first_child() {
        parts.push(format_node(&operand));
    }
    Doc::concat(parts)
}

fn arrow_body(mut head: Vec<Doc>, body: &SyntaxNode) -> Doc {
    if body.kind() == BLOCK {
        head.extend([Doc::text(" -> "), format_node(body)]);
        Doc::concat(head)
    } else {
        head.extend([
            Doc::text(" ->"),
            Doc::indent(Doc::concat(vec![Doc::Line, format_node(body)])),
        ]);
        Doc::group(Doc::concat(head))
    }
}

fn format_lambda(node: &SyntaxNode) -> Doc {
    let mut ch = node.children();
    let (Some(params), Some(body)) = (ch.next(), ch.next()) else {
        return node
            .first_child()
            .map_or_else(Doc::empty, |c| format_node(&c));
    };
    arrow_body(vec![format_node(&params)], &body)
}

fn format_arm(node: &SyntaxNode) -> Doc {
    let mut ch = node.children();
    let Some(pat) = ch.next() else {
        return Doc::empty();
    };
    let mut head = vec![format_node(&pat)];
    let mut body = None;
    for child in ch {
        if child.kind() == GUARD {
            head.extend([Doc::text(" "), format_node(&child)]);
        } else {
            body = Some(child);
        }
    }
    match body {
        Some(b) => arrow_body(head, &b),
        None => Doc::concat(head),
    }
}

fn format_apply(node: &SyntaxNode) -> Doc {
    let Some(head) = node.first_child() else {
        return Doc::empty();
    };
    let args = if has_token(node, LT) {
        format_delimited(node, LT, GT, "<", ">", false, Trailing::Standard)
    } else if has_token(node, L_PAREN) {
        format_delimited(node, L_PAREN, R_PAREN, "(", ")", false, Trailing::Standard)
    } else {
        Doc::empty()
    };
    Doc::concat(vec![format_node(&head), args])
}
