// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! Unpacks the compressed parts ("streams") of a PDF one after another, so the
//! upload check can search what a reader would see. Everything it does is
//! bounded for the whole file: the number of streams, the bytes read and the
//! bytes produced. What a damaged stream gave before it broke is searched and
//! counted like any other, because readers show it too.

use super::upload_security_service::normalize_pdf_name_escapes;
use crate::error::AppError;
use flate2::{Decompress, FlushDecompress, Status};

/// Total bytes a PDF's streams may unpack to while being checked.
pub(super) const PDF_INFLATE_BUDGET: usize = 32 * 1024 * 1024;

/// More streams than any document within the upload limit needs.
pub(super) const MAX_PDF_STREAMS: usize = 20_000;

/// Filters applied to one stream; real files use one or two.
const MAX_FILTERS: usize = 4;

const STEP: usize = 16 * 1024;

fn too_complex() -> AppError {
    AppError::UnprocessableEntity(
        "This PDF is too complex to check and cannot be accepted.".into(),
    )
}

pub(super) struct PdfStreams<'a> {
    bytes: &'a [u8],
    at: usize,
    seen: usize,
    input_left: usize,
    output_left: usize,
    inflater: Decompress,
}

impl<'a> PdfStreams<'a> {
    pub(super) fn new(bytes: &'a [u8]) -> Self {
        Self {
            bytes,
            at: 0,
            seen: 0,
            // Each byte belongs to one stream and is read once per filter.
            input_left: bytes.len().saturating_mul(MAX_FILTERS),
            output_left: PDF_INFLATE_BUDGET,
            inflater: Decompress::new(true),
        }
    }

    /// The next stream as its filters leave it; `None` after the last one.
    /// Streams without a filter are skipped: they are readable in the file.
    pub(super) fn next_unpacked(&mut self) -> Result<Option<Vec<u8>>, AppError> {
        while let Some((dictionary, start)) = self.next_start() {
            self.seen += 1;
            if self.seen > MAX_PDF_STREAMS {
                return Err(too_complex());
            }
            let dictionary = normalize_pdf_name_escapes(dictionary);
            if find_from(&dictionary, b"/Filter", 0).is_none() {
                continue;
            }
            let data = &self.bytes[start..];
            let (content, whole) = self.unpack(&dictionary, data)?;
            // Objects, and so actions, can only hide in an object stream: one
            // that does not open completely cannot be judged.
            if !whole && find_from(&dictionary, b"/ObjStm", 0).is_some() {
                return Err(too_complex());
            }
            if !content.is_empty() {
                return Ok(Some(content));
            }
        }
        Ok(None)
    }

    /// What stands between the previous stream and the next one (its
    /// dictionary is the end of it), and where the next one's data begins.
    fn next_start(&mut self) -> Option<(&'a [u8], usize)> {
        let bytes = self.bytes;
        let from = self.at;
        loop {
            let found = find_from(bytes, b"stream", self.at)?;
            self.at = found + b"stream".len();
            // `endstream` itself contains "stream".
            if bytes[..found].ends_with(b"end") {
                continue;
            }
            let mut start = self.at;
            if bytes.get(start) == Some(&b'\r') {
                start += 1;
            }
            if bytes.get(start) == Some(&b'\n') {
                start += 1;
            }
            let before = &bytes[from..found];
            let object = before.windows(3).rposition(|w| w == b"obj").unwrap_or(0);
            return Some((&before[object..], start));
        }
    }

    /// Undoes the stream's filters in order. The flag says whether every one
    /// was known and ran to its end.
    fn unpack(&mut self, dictionary: &[u8], raw: &[u8]) -> Result<(Vec<u8>, bool), AppError> {
        let filters = filter_names(dictionary);
        if filters.len() > MAX_FILTERS {
            return Err(too_complex());
        }
        // Named somewhere else in the file: try the usual one.
        if filters.is_empty() {
            return self.inflate(raw);
        }
        let mut content: Option<Vec<u8>> = None;
        for name in filters {
            let input = content.as_deref().unwrap_or(raw);
            let (output, whole) = match name {
                b"FlateDecode" | b"Fl" => self.inflate(input)?,
                b"ASCII85Decode" | b"A85" => self.ascii85(input)?,
                b"ASCIIHexDecode" | b"AHx" => self.ascii_hex(input)?,
                // Pictures and rare encodings.
                _ => return Ok((content.unwrap_or_default(), false)),
            };
            if !whole {
                return Ok((output, false));
            }
            content = Some(output);
        }
        Ok((content.unwrap_or_default(), true))
    }

    fn inflate(&mut self, input: &[u8]) -> Result<(Vec<u8>, bool), AppError> {
        self.inflater.reset(true);
        let mut output = Vec::new();
        let mut step = [0u8; STEP];
        loop {
            let read = self.inflater.total_in() as usize;
            let made = self.inflater.total_out() as usize;
            let rest = &input[read.min(input.len())..];
            let rest = &rest[..rest.len().min(STEP)];
            let status = self
                .inflater
                .decompress(rest, &mut step, FlushDecompress::None);
            let read = self.inflater.total_in() as usize - read;
            let made = self.inflater.total_out() as usize - made;
            self.charge(read, made)?;
            output.extend_from_slice(&step[..made]);
            match status {
                Ok(Status::StreamEnd) => return Ok((output, true)),
                Ok(_) if read + made > 0 => {}
                _ => return Ok((output, false)),
            }
        }
    }

    fn ascii85(&mut self, input: &[u8]) -> Result<(Vec<u8>, bool), AppError> {
        fn word(group: &[u8; 5]) -> [u8; 4] {
            group
                .iter()
                .fold(0u32, |sum, digit| {
                    sum.wrapping_mul(85).wrapping_add(u32::from(*digit))
                })
                .to_be_bytes()
        }
        let mut output = Vec::new();
        let mut group = [0u8; 5];
        let mut filled = 0;
        let mut ended = false;
        for &byte in input {
            let before = output.len();
            match byte {
                b'z' if filled == 0 => output.extend_from_slice(&[0; 4]),
                b'!'..=b'u' => {
                    group[filled] = byte - b'!';
                    filled += 1;
                    if filled == 5 {
                        output.extend_from_slice(&word(&group));
                        filled = 0;
                    }
                }
                byte if byte.is_ascii_whitespace() || byte == 0 => {}
                byte => {
                    ended = byte == b'~';
                    break;
                }
            }
            self.charge(1, output.len() - before)?;
        }
        if filled > 1 {
            group[filled..].fill(84);
            output.extend_from_slice(&word(&group)[..filled - 1]);
        }
        Ok((output, ended))
    }

    fn ascii_hex(&mut self, input: &[u8]) -> Result<(Vec<u8>, bool), AppError> {
        let mut output = Vec::new();
        let mut high = None;
        let mut ended = false;
        for &byte in input {
            let digit = (byte as char).to_digit(16).map(|d| d as u8);
            match (digit, high) {
                (Some(digit), None) => high = Some(digit),
                (Some(digit), Some(first)) => {
                    output.push((first << 4) | digit);
                    high = None;
                }
                (None, _) if byte.is_ascii_whitespace() || byte == 0 => {}
                (None, _) => {
                    ended = byte == b'>';
                    break;
                }
            }
            self.charge(1, 0)?;
        }
        output.extend(high.map(|first| first << 4));
        self.charge(0, output.len())?;
        Ok((output, ended))
    }

    fn charge(&mut self, read: usize, made: usize) -> Result<(), AppError> {
        let input = self.input_left.checked_sub(read);
        let output = self.output_left.checked_sub(made);
        (self.input_left, self.output_left) = input.zip(output).ok_or_else(too_complex)?;
        Ok(())
    }
}

/// The names after `/Filter`: one, or a list in brackets. Empty when the
/// dictionary points to them somewhere else.
fn filter_names(dictionary: &[u8]) -> Vec<&[u8]> {
    let key = b"/Filter";
    let Some(at) = find_from(dictionary, key, 0) else {
        return Vec::new();
    };
    let value = dictionary[at + key.len()..].trim_ascii_start();
    let list = match value.strip_prefix(b"[") {
        Some(list) => list.split(|b| *b == b']').next().unwrap_or_default(),
        None => value,
    };
    let is_end = |b: &u8| b.is_ascii_whitespace() || b"/[]<>()%\0".contains(b);
    let names = list.split(|b| *b == b'/').skip(1);
    let names = names.map(|name| name.split(is_end).next().unwrap_or_default());
    match value.first() {
        Some(b'[') => names.collect(),
        Some(b'/') => names.take(1).collect(),
        _ => Vec::new(),
    }
}

fn find_from(haystack: &[u8], needle: &[u8], from: usize) -> Option<usize> {
    haystack
        .get(from..)?
        .windows(needle.len())
        .position(|w| w == needle)
        .map(|i| i + from)
}
