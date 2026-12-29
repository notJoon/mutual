use std::{borrow::Cow, ops::Range};
use tree_sitter::{Parser, Query, QueryCursor, StreamingIterator};

/// Renders Mutual source with ANSI colors using the bundled highlight query.
pub struct Highlighter {
    parser: Parser,
    query: Query,
}

impl Default for Highlighter {
    fn default() -> Self {
        let language = crate::LANGUAGE.into();
        let mut parser = Parser::new();
        parser
            .set_language(&language)
            .expect("bundled Mutual grammar");
        Self {
            parser,
            query: Query::new(&language, crate::HIGHLIGHTS).expect("bundled Mutual highlights"),
        }
    }
}

impl Highlighter {
    /// Highlights an entire source file.
    pub fn highlight<'a>(&mut self, source: &'a str) -> Cow<'a, str> {
        self.highlight_range(source, 0..source.len())
    }

    /// Parses the full source and renders only the given UTF-8 byte range.
    /// The range must be on character boundaries, as for string slicing.
    pub fn highlight_range<'a>(&mut self, source: &'a str, bytes: Range<usize>) -> Cow<'a, str> {
        let text = &source[bytes.clone()];
        if text.is_empty() {
            return Cow::Borrowed(text);
        }
        let Some(tree) = self.parser.parse(source, None) else {
            return Cow::Borrowed(text);
        };
        let mut cursor = QueryCursor::new();
        cursor.set_byte_range(bytes.clone());
        let mut captures = cursor.captures(&self.query, tree.root_node(), source.as_bytes());
        let mut rendered = String::new();
        let mut end = bytes.start;
        while let Some((matched, index)) = captures.next() {
            let capture = matched.captures[*index];
            let range =
                capture.node.start_byte().max(bytes.start)..capture.node.end_byte().min(bytes.end);
            if range.is_empty() || range.start < end {
                continue;
            }
            let color = match self.query.capture_names()[capture.index as usize] {
                "keyword" => "\x1b[35m",
                "comment" => "\x1b[90m",
                "string" => "\x1b[32m",
                "number" | "constant.builtin" => "\x1b[33m",
                "type" | "constructor" | "variable.builtin" | "property" => "\x1b[36m",
                "operator" => "\x1b[37m",
                _ => "\x1b[34m",
            };
            rendered.push_str(&source[end..range.start]);
            rendered.push_str(color);
            rendered.push_str(&source[range.clone()]);
            rendered.push_str("\x1b[0m");
            end = range.end;
        }
        if end == bytes.start {
            return Cow::Borrowed(text);
        }
        rendered.push_str(&source[end..bytes.end]);
        Cow::Owned(rendered)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn highlights_tokens_without_changing_input() {
        let mut helper = Highlighter::default();
        assert_eq!(
            helper.highlight("mut n = 2i32 // 값"),
            "\x1b[35mmut\x1b[0m n \x1b[37m=\x1b[0m \x1b[33m2i32\x1b[0m \x1b[90m// 값\x1b[0m"
        );
        assert!(helper
            .highlight("print(true")
            .contains("\x1b[33mtrue\x1b[0m"));
    }
    #[test]
    fn highlights_specialized_calls() {
        let mut highlighter = Highlighter::default();
        for source in ["id::<u8>(1)", "value.id::<u8>(1)"] {
            assert!(
                highlighter.highlight(source).contains("\x1b[34mid\x1b[0m"),
                "{source}"
            );
        }
    }

    #[test]
    fn renders_only_the_requested_part_of_a_file() {
        let src = "fn main() {\n    // 한글 주석\n}";
        let start = src.find("한글").unwrap();
        assert_eq!(
            Highlighter::default().highlight_range(src, start..start + "한글".len()),
            "\x1b[90m한글\x1b[0m"
        );
    }
}
