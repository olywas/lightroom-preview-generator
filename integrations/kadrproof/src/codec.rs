use image::codecs::jpeg::JpegDecoder;
use image::imageops::{self, FilterType};
use image::metadata::Orientation;
use image::{DynamicImage, ImageDecoder, Rgb, RgbImage};
use moxcms::{ColorProfile, Layout, TransformOptions};
use std::fs::{self, File, Metadata};
use std::io::{Cursor, Read};
use std::path::Path;
use std::time::{Duration, Instant};

const EDGE: u32 = 1600;
const MAX_PIXELS: u64 = 120_000_000;
const MAX_DIMENSION: u32 = 20_000;
const MAX_RAW_BYTES: u64 = 256 * 1024 * 1024;
const MAX_JPEG_BYTES: u64 = 64 * 1024 * 1024;

#[derive(Clone, Copy)]
enum SourceKind {
    Jpeg,
    Raw,
    X3f,
}

impl SourceKind {
    fn from_path(path: &Path) -> Option<Self> {
        match path.extension()?.to_str()?.to_ascii_lowercase().as_str() {
            "jpg" | "jpeg" => Some(Self::Jpeg),
            "x3f" => Some(Self::X3f),
            "3fr" | "arq" | "arw" | "bay" | "cap" | "cr2" | "cr3" | "crw" | "dc2" | "dcr"
            | "dng" | "erf" | "fff" | "ia" | "iiq" | "k25" | "kc2" | "kdc" | "mdc" | "mef"
            | "mos" | "mrw" | "nef" | "nrw" | "orf" | "pef" | "pxn" | "qtk" | "raf" | "raw"
            | "rdc" | "rw2" | "rwl" | "sr2" | "srf" | "srw" | "sti" => Some(Self::Raw),
            _ => None,
        }
    }

    fn max_bytes(self) -> u64 {
        match self {
            Self::Jpeg => MAX_JPEG_BYTES,
            Self::Raw | Self::X3f => MAX_RAW_BYTES,
        }
    }
}

/// Checks the file type by extension without opening the original.
pub fn supported(path: &Path) -> bool {
    SourceKind::from_path(path).is_some()
}

/// Reads one local original and returns a metadata-free, lossy WebP.
pub fn encode(path: &Path, quality: u8) -> Result<Vec<u8>, String> {
    encode_observed(path, quality, None, None)
}

pub enum CodecPhase {
    Read,
    Generate,
}

pub fn encode_observed(
    path: &Path,
    quality: u8,
    guarded: Option<&File>,
    mut observe: Option<&mut dyn FnMut(CodecPhase, Duration, bool)>,
) -> Result<Vec<u8>, String> {
    if quality > 100 {
        return Err("CODEC_WEBP_QUALITY: Ustaw jakość w zakresie 0–100.".into());
    }
    let kind = SourceKind::from_path(path)
        .ok_or("CODEC_SOURCE_UNSUPPORTED: Wybierz obsługiwany plik RAW lub JPEG.")?;
    let read_started = observe.is_some().then(Instant::now);
    let source = read_source(path, guarded, kind.max_bytes());
    if let Some((observe, started)) = observe.as_mut().zip(read_started) {
        observe(CodecPhase::Read, started.elapsed(), source.is_err());
    }
    let source = source?;
    let generate_started = observe.is_some().then(Instant::now);
    let generated = generate(kind, source, quality);
    if let Some((observe, started)) = observe.zip(generate_started) {
        observe(CodecPhase::Generate, started.elapsed(), generated.is_err());
    }
    generated
}

fn generate(kind: SourceKind, source: Vec<u8>, quality: u8) -> Result<Vec<u8>, String> {
    let pixels = match kind {
        SourceKind::Jpeg => decode_jpeg(&source, None)?,
        SourceKind::X3f => x3f::decode(&source)?,
        SourceKind::Raw => {
            #[cfg(windows)]
            {
                let raw = native::RawFile::open(&source)?;
                raw.embedded().or_else(|_| raw.sensor())?
            }
            #[cfg(not(windows))]
            return Err("CODEC_RAW_PLATFORM: Dekoder RAW wymaga systemu Windows.".into());
        }
    };
    drop(source);
    encode_rgb(&pixels, quality)
}

fn read_source(path: &Path, guarded: Option<&File>, max_bytes: u64) -> Result<Vec<u8>, String> {
    // The engine has already checked the path and opened a fresh, read-only handle.
    // Reuse it for the bytes whose identity and timestamps it checks before publication.
    let opened;
    let mut file = if let Some(file) = guarded {
        file
    } else {
        let meta = fs::symlink_metadata(path).map_err(read_error)?;
        if !local_regular(&meta) {
            return Err("CODEC_SOURCE_LOCAL: Wybierz zwykły plik dostępny lokalnie.".into());
        }
        opened = File::open(path).map_err(read_error)?;
        &opened
    };
    let meta = file.metadata().map_err(read_error)?;
    if !local_regular(&meta) {
        return Err("CODEC_SOURCE_LOCAL: Wybierz zwykły plik dostępny lokalnie.".into());
    }
    let size = meta.len();
    if size == 0 {
        return Err("CODEC_SOURCE_EMPTY: Plik zdjęcia jest pusty.".into());
    }
    if size > max_bytes {
        return Err(format!(
            "CODEC_SOURCE_SIZE: Plik ma {size} B. Maksymalny rozmiar to {max_bytes} B."
        ));
    }
    let size = size as usize;
    let mut bytes = Vec::new();
    bytes
        .try_reserve_exact(size)
        .map_err(|_| "CODEC_SOURCE_MEMORY: Brakuje pamięci na wczytanie zdjęcia.")?;
    bytes.resize(size, 0);
    file.read_exact(&mut bytes).map_err(read_error)?;
    if file.read(&mut [0]).map_err(read_error)? != 0 {
        return Err(
            "CODEC_SOURCE_CHANGED: Plik zmienił rozmiar podczas odczytu. Spróbuj ponownie.".into(),
        );
    }
    Ok(bytes)
}

fn local_regular(meta: &Metadata) -> bool {
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        const REPARSE_POINT: u32 = 0x400;
        const OFFLINE: u32 = 0x1000;
        const RECALL_ON_OPEN: u32 = 0x0004_0000;
        const UNPINNED: u32 = 0x0010_0000;
        const RECALL_ON_DATA_ACCESS: u32 = 0x0040_0000;
        if meta.file_attributes()
            & (REPARSE_POINT | OFFLINE | RECALL_ON_OPEN | UNPINNED | RECALL_ON_DATA_ACCESS)
            != 0
        {
            return false;
        }
    }
    meta.is_file()
}

fn read_error(error: std::io::Error) -> String {
    format!("CODEC_SOURCE_READ: Nie udało się odczytać zdjęcia. Sprawdź dostęp do pliku. ({error})")
}

fn check_dimensions(width: u32, height: u32) -> Result<(), String> {
    if width == 0
        || height == 0
        || width.max(height) > MAX_DIMENSION
        || u64::from(width) * u64::from(height) > MAX_PIXELS
    {
        return Err(format!(
            "CODEC_IMAGE_LIMIT: Zdjęcie o wymiarach {width} × {height} przekracza limit dekodera lub jest uszkodzone."
        ));
    }
    Ok(())
}

struct RawFrame {
    width: u32,
    height: u32,
    orientation: Orientation,
}

fn decode_jpeg(bytes: &[u8], raw: Option<RawFrame>) -> Result<RgbImage, String> {
    decode_jpeg_with_orientation(bytes, |width, height, jpeg_orientation| {
        if let Some(raw) = raw {
            let expected_edge = EDGE.min(raw.width.max(raw.height));
            let aspect = (f64::from(width) * f64::from(raw.height))
                / (f64::from(height) * f64::from(raw.width));
            if width.max(height) < expected_edge
                || (aspect - 1.0).abs() > 0.03
                || jpeg_orientation.is_some_and(|value| value != raw.orientation)
            {
                return Err(
                    "CODEC_RAW_PREVIEW_FRAME: Podgląd nie odpowiada pełnemu kadrowi RAW.".into(),
                );
            }
            Ok(raw.orientation)
        } else {
            Ok(jpeg_orientation.unwrap_or(Orientation::NoTransforms))
        }
    })
}

fn decode_jpeg_with_orientation(
    bytes: &[u8],
    orientation: impl FnOnce(u32, u32, Option<Orientation>) -> Result<Orientation, String>,
) -> Result<RgbImage, String> {
    if !bytes.starts_with(&[0xff, 0xd8]) || !bytes.windows(2).rev().any(|b| b == [0xff, 0xd9]) {
        return Err("CODEC_JPEG_INVALID: Zdjęcie JPEG jest niekompletne lub uszkodzone.".into());
    }
    let jpeg_error = |error| format!("CODEC_JPEG_INVALID: Nie udało się odczytać JPEG. ({error})");
    let mut decoder = JpegDecoder::new(Cursor::new(bytes)).map_err(jpeg_error)?;
    let (width, height) = decoder.dimensions();
    check_dimensions(width, height)?;
    let jpeg_orientation = decoder
        .exif_metadata()
        .map_err(jpeg_error)?
        .as_deref()
        .and_then(Orientation::from_exif_chunk);
    let orientation = orientation(width, height, jpeg_orientation)?;
    let icc = decoder.icc_profile().map_err(jpeg_error)?;
    let full = DynamicImage::from_decoder(decoder).map_err(jpeg_error)?;
    let mut small = if width.max(height) > EDGE {
        full.resize(EDGE, EDGE, FilterType::Lanczos3)
    } else {
        full
    };
    small.apply_orientation(orientation);
    Ok(to_srgb(small, icc.as_deref()))
}

fn to_srgb(image: DynamicImage, icc: Option<&[u8]>) -> RgbImage {
    fn transform(image: &DynamicImage, icc: &[u8]) -> Option<RgbImage> {
        let profile = ColorProfile::new_from_slice(icc).ok()?;
        let (input, layout): (&[u8], Layout) = match image {
            DynamicImage::ImageLuma8(pixels) => (pixels, Layout::Gray),
            DynamicImage::ImageRgb8(pixels) => (pixels, Layout::Rgb),
            _ => return None,
        };
        let srgb = ColorProfile::new_srgb();
        let transform = profile
            .create_transform_8bit(layout, &srgb, Layout::Rgb, TransformOptions::default())
            .ok()?;
        let mut output = RgbImage::new(image.width(), image.height());
        transform.transform(input, output.as_mut()).ok()?;
        Some(output)
    }

    icc.filter(|bytes| bytes.len() <= 1024 * 1024)
        .and_then(|bytes| transform(&image, bytes))
        .unwrap_or_else(|| image.into_rgb8())
}

fn scale_bitmap(bytes: &[u8], width: u32, height: u32) -> Result<RgbImage, String> {
    let borrowed = image::ImageBuffer::<Rgb<u8>, _>::from_raw(width, height, bytes)
        .ok_or("CODEC_RAW_BITMAP: Dekoder nie zwrócił pełnego obrazu RAW.")?;
    if width.max(height) <= EDGE {
        return RgbImage::from_raw(width, height, bytes.to_vec())
            .ok_or_else(|| "CODEC_RAW_BITMAP: Dekoder nie zwrócił pełnego obrazu RAW.".into());
    }
    let edge = width.max(height);
    let scale = |side: u32| ((side * EDGE + edge / 2) / edge).max(1);
    Ok(imageops::resize(
        &borrowed,
        scale(width),
        scale(height),
        FilterType::Lanczos3,
    ))
}

fn encode_rgb(image: &RgbImage, quality: u8) -> Result<Vec<u8>, String> {
    let mut config = webp::WebPConfig::new()
        .map_err(|_| "CODEC_WEBP_CONFIG: Nie udało się uruchomić kodera WebP.")?;
    config.lossless = 0;
    config.quality = f32::from(quality);
    config.method = 5;
    webp::Encoder::from_rgb(image.as_raw(), image.width(), image.height())
        .encode_advanced(&config)
        .map(|encoded| encoded.to_vec())
        .map_err(|error| {
            format!("CODEC_WEBP_ENCODE: Nie udało się zakodować podglądu WebP. ({error:?})")
        })
}

#[cfg(windows)]
#[path = "codec/native.rs"]
mod native;

#[path = "codec/x3f.rs"]
mod x3f;

#[cfg(test)]
#[path = "codec/tests.rs"]
mod tests;
