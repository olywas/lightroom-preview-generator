use super::*;
use image::codecs::jpeg::JpegEncoder;
use image::{ExtendedColorType, ImageEncoder};
use std::fs;

#[test]
fn guarded_decode_uses_the_open_file_without_reopening_by_name() {
    let root = tempfile::tempdir().unwrap();
    let original = root.path().join("photo.jpg");
    write_jpeg(&original, 256, 200, 1);
    let expected = encode(&original, 80).unwrap();
    let source = File::open(&original).unwrap();
    let same_kind = root.path().join("unopened.jpg");
    assert_eq!(
        encode_observed(&same_kind, 80, Some(&source), None).unwrap(),
        expected
    );
}

fn write_jpeg(path: &Path, width: u32, height: u32, orientation: u8) {
    let pixels = RgbImage::from_fn(width, height, |x, y| {
        image::Rgb([(x * 97 % 251) as u8, (y * 71 % 241) as u8, (x ^ y) as u8])
    });
    let mut jpeg = Vec::new();
    let mut encoder = JpegEncoder::new_with_quality(&mut jpeg, 94);
    let exif = [
        b'I',
        b'I',
        42,
        0,
        8,
        0,
        0,
        0,
        1,
        0,
        0x12,
        0x01,
        3,
        0,
        1,
        0,
        0,
        0,
        orientation,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
    ];
    encoder.set_exif_metadata(exif.to_vec()).unwrap();
    encoder
        .encode(pixels.as_raw(), width, height, ExtendedColorType::Rgb8)
        .unwrap();
    fs::write(path, jpeg).unwrap();
}

fn dims(webp: &[u8]) -> (u32, u32) {
    assert_eq!(&webp[0..4], b"RIFF");
    assert_eq!(&webp[8..16], b"WEBPVP8 ");
    let decoded = webp::Decoder::new(webp).decode().unwrap();
    (decoded.width(), decoded.height())
}

#[test]
fn encodes_oriented_jpeg_without_upscaling_or_changing_source() {
    let tmp = tempfile::tempdir().unwrap();
    let path = tmp.path().join("Zażółć zdjęcie.JpEg");
    write_jpeg(&path, 317, 131, 6);
    let original = fs::read(&path).unwrap();
    assert!(supported(&path));
    assert_eq!(dims(&encode(&path, 80).unwrap()), (131, 317));
    assert_eq!(fs::read(path).unwrap(), original);
}

#[test]
fn clamps_long_edge_with_real_lossy_quality_at_both_boundary_values() {
    let tmp = tempfile::tempdir().unwrap();
    let path = tmp.path().join("duże.jpg");
    write_jpeg(&path, 2100, 350, 1);
    let low = encode(&path, 0).unwrap();
    let high = encode(&path, 100).unwrap();
    assert_eq!(dims(&low), (1600, 267));
    assert_eq!(dims(&high), (1600, 267));
    assert!(low.len() < high.len());
    assert!(encode(&path, 101).is_err());
}

#[test]
fn rejects_unknown_extensions_and_corrupt_jpeg() {
    let tmp = tempfile::tempdir().unwrap();
    let bad_jpeg = tmp.path().join("broken.jpg");
    fs::write(&bad_jpeg, b"wrong bytes").unwrap();
    assert!(encode(&bad_jpeg, 80).is_err());
    assert!(!supported(Path::new("other.png")));
    assert!(supported(Path::new("test.CR3")));
    assert!(supported(Path::new("test.NEF")));
    assert!(supported(Path::new("test.ArW")));
    assert!(supported(Path::new("test.DNG")));
    assert!(supported(Path::new("test.X3F")));
    write_jpeg(&bad_jpeg, 100, 100, 1);
    let mut truncated = fs::read(&bad_jpeg).unwrap();
    truncated.truncate(truncated.len() - 3);
    fs::write(&bad_jpeg, truncated).unwrap();
    assert!(encode(&bad_jpeg, 80).is_err());
}

#[test]
fn selects_legacy_camera_raw_and_skips_ordinary_non_photo_files() {
    for extension in [
        "bay", "cap", "dc2", "ia", "k25", "kc2", "mdc", "pxn", "qtk", "rdc", "sti",
    ] {
        assert!(
            supported(Path::new(&format!("photo.{extension}"))),
            "{extension}"
        );
    }
    for name in [
        "no-extension",
        "photo.mov",
        "notes.txt",
        "export.tiff",
        "adjustments.xmp",
    ] {
        assert!(!supported(Path::new(name)), "{name}");
    }
}

fn x3f_preview(sections: &[(u32, u32, u32, u32, &[u8])], rotation: u32) -> Vec<u8> {
    let mut bytes = vec![0; 40];
    bytes[..4].copy_from_slice(b"FOVb");
    bytes[4..8].copy_from_slice(&0x0002_0000u32.to_le_bytes());
    bytes[28..32].copy_from_slice(&300u32.to_le_bytes());
    bytes[32..36].copy_from_slice(&200u32.to_le_bytes());
    bytes[36..40].copy_from_slice(&rotation.to_le_bytes());
    let mut entries = Vec::new();
    for &(format, width, height, stride, body) in sections {
        let start = bytes.len() as u32;
        bytes.extend_from_slice(b"SECi");
        for field in [0x0002_0000, 2, format, width, height, stride] {
            bytes.extend_from_slice(&field.to_le_bytes());
        }
        bytes.extend_from_slice(body);
        bytes.resize(bytes.len().next_multiple_of(4), 0);
        entries.extend_from_slice(&start.to_le_bytes());
        entries.extend_from_slice(&(bytes.len() as u32 - start).to_le_bytes());
        entries.extend_from_slice(b"IMA2");
    }
    let directory = bytes.len() as u32;
    bytes.extend_from_slice(b"SECd");
    bytes.extend_from_slice(&0x0002_0000u32.to_le_bytes());
    bytes.extend_from_slice(&(sections.len() as u32).to_le_bytes());
    bytes.extend_from_slice(&entries);
    bytes.extend_from_slice(&directory.to_le_bytes());
    bytes
}

#[test]
fn x3f_uses_largest_supported_bitmap_and_applies_container_orientation() {
    let tmp = tempfile::tempdir().unwrap();
    let path = tmp.path().join("preview.X3f");
    let bytes = x3f_preview(&[(3, 3, 2, 12, &[80; 24]), (3, 6, 4, 20, &[40; 80])], 90);
    fs::write(&path, &bytes).unwrap();
    assert_eq!(dims(&encode(&path, 80).unwrap()), (4, 6));
    assert_eq!(fs::read(path).unwrap(), bytes);
}

#[test]
fn x3f_orients_a_jpeg_using_the_container_rotation() {
    let tmp = tempfile::tempdir().unwrap();
    let jpeg = tmp.path().join("camera.jpg");
    write_jpeg(&jpeg, 120, 80, 1);
    let path = tmp.path().join("camera.X3F");
    let jpeg = fs::read(jpeg).unwrap();
    fs::write(&path, x3f_preview(&[(18, 120, 80, 0, &jpeg)], 90)).unwrap();
    assert_eq!(dims(&encode(&path, 80).unwrap()), (80, 120));
}

#[test]
fn x3f_rejects_an_invalid_directory_and_an_incomplete_rgb_section() {
    let tmp = tempfile::tempdir().unwrap();
    let path = tmp.path().join("broken.X3F");
    let mut bytes = x3f_preview(&[(3, 6, 4, 20, &[0; 40])], 0);
    fs::write(&path, &bytes).unwrap();
    assert!(
        encode(&path, 80)
            .unwrap_err()
            .starts_with("CODEC_X3F_PREVIEW:")
    );

    let pointer = bytes.len() - 4;
    bytes[pointer..].copy_from_slice(&u32::MAX.to_le_bytes());
    fs::write(&path, &bytes).unwrap();
    assert!(
        encode(&path, 80)
            .unwrap_err()
            .starts_with("CODEC_X3F_CONTAINER:")
    );
}

#[test]
fn rejects_over_limit_input_before_reading_it() {
    let tmp = tempfile::tempdir().unwrap();
    let path = tmp.path().join("too-large.jpg");
    File::create(&path)
        .unwrap()
        .set_len(MAX_JPEG_BYTES + 1)
        .unwrap();
    assert!(
        encode(&path, 80)
            .unwrap_err()
            .starts_with("CODEC_SOURCE_SIZE")
    );
}

#[test]
fn reports_the_size_limit_for_an_oversized_sony_arq() {
    let tmp = tempfile::tempdir().unwrap();
    let path = tmp.path().join("pixel-shift.ARQ");
    File::create(&path)
        .unwrap()
        .set_len(MAX_RAW_BYTES + 1)
        .unwrap();
    assert!(supported(&path));
    assert!(
        encode(&path, 80)
            .unwrap_err()
            .starts_with("CODEC_SOURCE_SIZE:")
    );
}

#[test]
fn transforms_embedded_jpeg_colour_profile_to_srgb() {
    let icc = ColorProfile::new_display_p3().encode().unwrap();
    let pixel = image::Rgb([183, 135, 95]);
    let original = RgbImage::from_pixel(16, 16, pixel);
    let mut untagged = Vec::new();
    JpegEncoder::new_with_quality(&mut untagged, 100)
        .encode(original.as_raw(), 16, 16, ExtendedColorType::Rgb8)
        .unwrap();
    let mut tagged = Vec::new();
    let mut encoder = JpegEncoder::new_with_quality(&mut tagged, 100);
    encoder.set_icc_profile(icc).unwrap();
    encoder
        .encode(original.as_raw(), 16, 16, ExtendedColorType::Rgb8)
        .unwrap();
    let unchanged = decode_jpeg(&untagged, None).unwrap();
    let transformed = decode_jpeg(&tagged, None).unwrap();
    assert!(transformed.get_pixel(0, 0).0[0] > unchanged.get_pixel(0, 0).0[0] + 4);
    assert!(transformed.get_pixel(0, 0).0[2] < unchanged.get_pixel(0, 0).0[2] - 4);
}

#[test]
fn rejects_oversized_dimensions_before_decoding_pixels() {
    let tmp = tempfile::tempdir().unwrap();
    let path = tmp.path().join("large-header.jpg");
    write_jpeg(&path, 100, 100, 1);
    let mut jpeg = fs::read(&path).unwrap();
    let sof = jpeg
        .windows(2)
        .position(|bytes| bytes == [0xff, 0xc0])
        .unwrap();
    jpeg[sof + 5..sof + 9].copy_from_slice(&[0x60, 0x00, 0x60, 0x00]);
    fs::write(&path, jpeg).unwrap();
    assert!(
        encode(&path, 80)
            .unwrap_err()
            .starts_with("CODEC_IMAGE_LIMIT")
    );
}

#[cfg(windows)]
#[test]
#[ignore = "requires staged official LibRaw DLL and the existing EOS R + R6 fixtures"]
fn real_cr3_embedded_and_sensor_paths() {
    let fixture_root = std::env::var_os("KADRPROOF_CODEC_FIXTURES")
        .map(std::path::PathBuf::from)
        .expect("Set KADRPROOF_CODEC_FIXTURES to the project work folder");
    for (fixture, expected) in [
        ("wp-nc-cr3-audyt-1208/Canon-EOS-R.CR3", (1600, 1067)),
        ("wp-cr3-webp-bench-1208/Canon-EOS-R6-4662.CR3", (1600, 1067)),
    ] {
        let path = fixture_root.join(fixture);
        let source = fs::read(&path).unwrap();
        let raw = native::RawFile::open(&source).unwrap();
        assert!(
            raw.embedded().is_ok(),
            "Cannot use the embedded JPEG in {fixture}"
        );
        let sensor = raw.sensor().unwrap();
        let (width, height) = dims(&encode_rgb(&sensor, 80).unwrap());
        assert_eq!(width, 1600);
        assert!(
            height.abs_diff(expected.1) <= 3,
            "Sensor frame {width}×{height} in {fixture}"
        );
        let low = encode(&path, 72).unwrap();
        let high = encode(&path, 86).unwrap();
        assert_eq!(dims(&low), expected);
        assert_eq!(dims(&high), expected);
        assert!(low.len() < high.len());
        assert_eq!(fs::read(path).unwrap(), source);
        eprintln!(
            "{fixture}: sensor={width}×{height}, JPEG={}×{}, Q72={} B, Q86={} B",
            expected.0,
            expected.1,
            low.len(),
            high.len()
        );
    }

    let tmp = tempfile::tempdir().unwrap();
    let corrupt = tmp.path().join("uszkodzone.CR3");
    fs::write(&corrupt, b"wrong bytes").unwrap();
    assert!(encode(&corrupt, 80).is_err());
    let mut truncated =
        fs::read(fixture_root.join("wp-nc-cr3-audyt-1208/Canon-EOS-R.CR3")).unwrap();
    truncated.truncate(1024);
    fs::write(&corrupt, truncated).unwrap();
    assert!(encode(&corrupt, 80).is_err());
}

#[cfg(windows)]
#[test]
#[ignore = "requires staged official LibRaw DLL and the existing public RAW fixtures"]
fn real_raw_format_matrix() {
    let fixture_root = std::env::var_os("KADRPROOF_CODEC_FIXTURES")
        .map(std::path::PathBuf::from)
        .expect("Set KADRPROOF_CODEC_FIXTURES to the project work folder");
    let directory = fixture_root.join("preview-launcher-engine-tests/public-raw");
    let mut count = 0;
    for entry in fs::read_dir(directory).unwrap() {
        let path = entry.unwrap().path();
        assert!(supported(&path));
        let source = fs::read(&path).unwrap();
        let result =
            encode(&path, 80).unwrap_or_else(|error| panic!("{}: {error}", path.display()));
        let (width, height) = dims(&result);
        assert!(width > 0 && height > 0 && width.max(height) <= 1600);
        if path.extension().is_some_and(|ext| ext == "X3F") {
            assert_eq!((width, height), (567, 378));
        }
        assert_eq!(fs::read(&path).unwrap(), source);
        eprintln!(
            "{}: {width}×{height}, {} B",
            path.file_name().unwrap().display(),
            result.len()
        );
        count += 1;
    }
    assert_eq!(count, 12, "Unexpected number of RAW fixtures");

    // Alter only a test copy's IFD0 orientation, preserving the original Bayer data.
    let mut vertical =
        fs::read(fixture_root.join("preview-launcher-engine-tests/public-raw/pixls-Canon.DNG"))
            .unwrap();
    assert_eq!(&vertical[130..140], &[0x12, 0x01, 3, 0, 1, 0, 0, 0, 1, 0]);
    vertical[138] = 6;
    let tmp = tempfile::tempdir().unwrap();
    let path = tmp.path().join("pionowy.DNG");
    fs::write(&path, vertical).unwrap();
    assert_eq!(dims(&encode(&path, 80).unwrap()), (540, 960));
}

#[cfg(windows)]
#[test]
#[ignore = "requires staged official LibRaw DLL and the public fixtures for RAW-UI-FOLDER-1209"]
fn real_sigma_and_legacy_raw_files() {
    let fixture_root = std::env::var_os("KADRPROOF_CODEC_FIXTURES")
        .map(std::path::PathBuf::from)
        .expect("Set KADRPROOF_CODEC_FIXTURES to the project work folder");
    for (name, expected_edge) in [
        ("Sigma-SD14.X3F", 1600),
        ("Sigma-DP2-Quattro.X3F", 1600),
        ("Minolta-RD175.MDC", 1534),
        ("Sinar-eVolution75.STI", 1600),
    ] {
        let path = fixture_root
            .join("kadrproof-codec-1209/raw-ui-folder-1209")
            .join(name);
        assert!(supported(&path));
        let original = fs::read(&path).unwrap();
        let output = encode(&path, 80).unwrap_or_else(|error| panic!("{name}: {error}"));
        let (width, height) = dims(&output);
        assert_eq!(width.max(height), expected_edge, "{name}: {width}×{height}");
        assert_eq!(fs::read(path).unwrap(), original);
        eprintln!("{name}: {width}×{height}, {} B", output.len());
    }
}
