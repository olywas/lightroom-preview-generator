use super::{
    DynamicImage, MAX_JPEG_BYTES, Orientation, RawFrame, RgbImage, check_dimensions,
    decode_jpeg_with_orientation, scale_bitmap,
};

const MAX_SECTIONS: usize = 64;
const ENTRY_BYTES: usize = 12;
const IMAGE_HEADER_BYTES: usize = 28;
const CONTAINER_ERROR: &str = "CODEC_X3F_CONTAINER: Nie można odczytać struktury zdjęcia Sigma X3F. Sprawdź pełną kopię pliku lub wyeksportuj JPEG.";
const PREVIEW_ERROR: &str = "CODEC_X3F_PREVIEW: Zdjęcie Sigma X3F nie zawiera dostępnego podglądu JPEG ani RGB. Wyeksportuj JPEG z programu Sigma Photo Pro.";

pub(super) fn decode(source: &[u8]) -> Result<RgbImage, String> {
    let (frame, directory_start, entries) = container(source).ok_or(CONTAINER_ERROR)?;
    let (entries, _) = entries.as_chunks::<ENTRY_BYTES>();
    let preview = entries
        .iter()
        .filter_map(|entry| Preview::from_entry(&source[..directory_start], entry, &frame))
        .max_by_key(|preview| u64::from(preview.width) * u64::from(preview.height))
        .ok_or(PREVIEW_ERROR)?;

    match preview.rgb_stride {
        None => decode_jpeg_with_orientation(preview.bytes, |width, height, _| {
            if (width, height) != (preview.width, preview.height) {
                return Err("Wymiary JPEG nie odpowiadają nagłówkowi podglądu.".into());
            }
            Ok(frame.orientation)
        })
        .map_err(|error| format!("{PREVIEW_ERROR} ({error})")),
        Some(stride) => {
            let row_bytes = preview.width as usize * 3;
            let mut pixels = Vec::new();
            pixels
                .try_reserve_exact(row_bytes * preview.height as usize)
                .map_err(
                    |_| "CODEC_SOURCE_MEMORY: Brakuje pamięci na wczytanie podglądu zdjęcia.",
                )?;
            for row in preview.bytes.chunks_exact(stride) {
                pixels.extend_from_slice(&row[..row_bytes]);
            }
            let mut image =
                DynamicImage::ImageRgb8(scale_bitmap(&pixels, preview.width, preview.height)?);
            image.apply_orientation(frame.orientation);
            Ok(image.into_rgb8())
        }
    }
}

// Foveon X3F external specification, sections 2 and 3.2. Quattro v4 moves
// width/height/orientation by 12 bytes, as documented in LibRaw's X3F reader.
fn container(source: &[u8]) -> Option<(RawFrame, usize, &[u8])> {
    if !source.starts_with(b"FOVb") {
        return None;
    }
    let frame_offset = match word(source, 4)? >> 16 {
        1..=3 => 28,
        4 => 40,
        _ => return None,
    };
    let width = word(source, frame_offset)?;
    let height = word(source, frame_offset + 4)?;
    check_dimensions(width, height).ok()?;
    let orientation = match word(source, frame_offset + 8)? {
        0 => Orientation::NoTransforms,
        90 => Orientation::Rotate90,
        180 => Orientation::Rotate180,
        270 => Orientation::Rotate270,
        _ => return None,
    };

    let pointer = source.len().checked_sub(4)?;
    let start = word(source, pointer)? as usize;
    if start < frame_offset + 12 || !start.is_multiple_of(4) {
        return None;
    }
    let directory = source.get(start..pointer)?;
    if !directory.starts_with(b"SECd") || word(directory, 4)? != 0x0002_0000 {
        return None;
    }
    let count = word(directory, 8)? as usize;
    if count > MAX_SECTIONS {
        return None;
    }
    let entries = directory.get(12..12 + count * ENTRY_BYTES)?;
    Some((
        RawFrame {
            width,
            height,
            orientation,
        },
        start,
        entries,
    ))
}

struct Preview<'a> {
    width: u32,
    height: u32,
    bytes: &'a [u8],
    rgb_stride: Option<usize>,
}

impl<'a> Preview<'a> {
    fn from_entry(source: &'a [u8], entry: &[u8], frame: &RawFrame) -> Option<Self> {
        if !matches!(entry.get(8..12)?, b"IMAG" | b"IMA2") {
            return None;
        }
        let start = word(entry, 0)? as usize;
        let length = word(entry, 4)? as usize;
        if start < 40 || !start.is_multiple_of(4) || length < IMAGE_HEADER_BYTES {
            return None;
        }
        let section = source.get(start..start.checked_add(length)?)?;
        if !section.starts_with(b"SECi")
            || word(section, 4)? != 0x0002_0000
            || word(section, 8)? != 2
        {
            return None;
        }
        let width = word(section, 16)?;
        let height = word(section, 20)?;
        check_dimensions(width, height).ok()?;
        let aspect = (f64::from(width) * f64::from(frame.height))
            / (f64::from(height) * f64::from(frame.width));
        if (aspect - 1.0).abs() > 0.03 || (length - IMAGE_HEADER_BYTES) as u64 > MAX_JPEG_BYTES {
            return None;
        }

        let mut bytes = &section[IMAGE_HEADER_BYTES..];
        let rgb_stride = match word(section, 12)? {
            3 => {
                let stride = word(section, 24)? as usize;
                if stride != (width as usize * 3).next_multiple_of(4) {
                    return None;
                }
                bytes = bytes.get(..stride * height as usize)?;
                Some(stride)
            }
            18 if bytes.starts_with(&[0xFF, 0xD8]) => None,
            _ => return None,
        };
        Some(Self {
            width,
            height,
            bytes,
            rgb_stride,
        })
    }
}

fn word(bytes: &[u8], offset: usize) -> Option<u32> {
    Some(u32::from_le_bytes(
        bytes.get(offset..offset + 4)?.try_into().ok()?,
    ))
}
