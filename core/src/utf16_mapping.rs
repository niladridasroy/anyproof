/// Converts between Unicode-scalar indices (what Harper reports) and UTF-16 code-unit offsets (what macOS
/// Accessibility uses), for one exact snapshot of text.
pub struct Utf16Mapping {
    /// `utf16_offset_by_char[i]` is the UTF-16 offset where char `i` starts; the last entry is the total length.
    utf16_offset_by_char: Vec<u32>,
}

impl Utf16Mapping {
    pub fn new(text: &str) -> Self {
        let mut utf16_offset_by_char = Vec::with_capacity(text.len() + 1);
        let mut offset = 0u32;
        for character in text.chars() {
            utf16_offset_by_char.push(offset);
            offset += character.len_utf16() as u32;
        }
        utf16_offset_by_char.push(offset);
        Self { utf16_offset_by_char }
    }

    pub fn char_count(&self) -> usize {
        self.utf16_offset_by_char.len() - 1
    }

    pub fn utf16_length(&self) -> u32 {
        *self.utf16_offset_by_char.last().unwrap_or(&0)
    }

    /// The UTF-16 range of an exclusive char span, or None if the span is reversed or out of bounds.
    pub fn utf16_range(&self, char_start: usize, char_end: usize) -> Option<(u32, u32)> {
        if char_start > char_end || char_end > self.char_count() {
            return None;
        }
        Some((self.utf16_offset_by_char[char_start], self.utf16_offset_by_char[char_end]))
    }
}

/// The substring at a UTF-16 range, or None if the range splits a surrogate pair or is out of bounds.
pub fn utf16_substring(text: &str, start: u32, end: u32) -> Option<String> {
    let units: Vec<u16> = text.encode_utf16().collect();
    let (start, end) = (start as usize, end as usize);
    if start > end || end > units.len() {
        return None;
    }
    String::from_utf16(&units[start..end]).ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn surrogate_pairs_and_combining_marks_map_exactly() {
        let text = "a\u{1F44D}\u{1F3FD}e\u{0301}\u{65E5}\r\n";
        let mapping = Utf16Mapping::new(text);
        assert_eq!(mapping.char_count(), 8);
        assert_eq!(mapping.utf16_range(1, 3), Some((1, 5)));
        assert_eq!(utf16_substring(text, 1, 5).as_deref(), Some("\u{1F44D}\u{1F3FD}"));
        assert_eq!(mapping.utf16_range(3, 5), Some((5, 7)));
        assert_eq!(mapping.utf16_length(), 10);
        assert_eq!(mapping.utf16_range(5, 4), None);
        assert_eq!(utf16_substring(text, 1, 2), None);
    }
}
