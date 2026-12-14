use super::{
    MAX_JPEG_BYTES, Orientation, RawFrame, RgbImage, check_dimensions, decode_jpeg, scale_bitmap,
};
use libloading::os::windows::{
    LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR, LOAD_LIBRARY_SEARCH_SYSTEM32, Library,
};
use std::ffi::{c_float, c_int, c_uint, c_void};
use std::marker::PhantomData;
use std::path::PathBuf;
use std::ptr::{self, NonNull};
use std::sync::{Mutex, OnceLock};

const VERSION_0_22_3: c_int = (22 << 8) | 3;
const IMAGE_JPEG: c_int = 1;
const IMAGE_BITMAP: c_int = 2;
const RGB_CHANNELS: u16 = 3;

// Prefixes of libraw_data_t and libraw_image_sizes_t from the pinned 0.22.3 headers.
#[repr(C)]
struct RawDataPrefix {
    image: *mut [u16; 4],
    sizes: RawSizesPrefix,
}

#[repr(C)]
struct RawSizesPrefix {
    raw_height: u16,
    raw_width: u16,
    height: u16,
    width: u16,
    top_margin: u16,
    left_margin: u16,
    iheight: u16,
    iwidth: u16,
    raw_pitch: c_uint,
    pixel_aspect: f64,
    flip: c_int,
}

#[repr(C)]
struct ProcessedImage {
    kind: c_int,
    height: u16,
    width: u16,
    colors: u16,
    bits: u16,
    data_size: c_uint,
    data: [u8; 1],
}

type RawPointer = *mut RawDataPrefix;
type RawOperation = unsafe extern "C" fn(RawPointer) -> c_int;
type RawMemory = unsafe extern "C" fn(RawPointer, *mut c_int) -> *mut ProcessedImage;
type RawSetting = unsafe extern "C" fn(RawPointer, c_int);

struct LibRaw {
    _dll: Library,
    init: unsafe extern "C" fn(c_uint) -> RawPointer,
    close: unsafe extern "C" fn(RawPointer),
    open_buffer: unsafe extern "C" fn(RawPointer, *const c_void, usize) -> c_int,
    unpack_thumb: RawOperation,
    make_thumb: RawMemory,
    unpack: RawOperation,
    set_output_color: RawSetting,
    set_output_bps: RawSetting,
    set_demosaic: RawSetting,
    get_cam_mul: unsafe extern "C" fn(RawPointer, c_int) -> c_float,
    set_user_mul: unsafe extern "C" fn(RawPointer, c_int, c_float),
    process: RawOperation,
    make_image: RawMemory,
    clear_mem: unsafe extern "C" fn(*mut ProcessedImage),
}

static LIBRAW: OnceLock<Result<LibRaw, String>> = OnceLock::new();
static SENSOR_DECODING: Mutex<()> = Mutex::new(());

impl LibRaw {
    fn load() -> Result<Self, String> {
        let exe = std::env::current_exe().map_err(|error| {
            format!("CODEC_RAW_LIBRARY: Nie udało się ustalić pliku programu. ({error})")
        })?;
        let directory = exe
            .parent()
            .ok_or("CODEC_RAW_LIBRARY: Brakuje katalogu programu.")?;
        #[cfg(test)]
        let test_runtime = std::env::var_os("KADRPROOF_CODEC_TEST_RUNTIME");
        #[cfg(not(test))]
        let test_runtime: Option<std::ffi::OsString> = None;
        let dll_path = test_runtime
            .map(PathBuf::from)
            .unwrap_or_else(|| directory.join("codec"))
            .join("libraw.dll");
        // The installer places the official x64 DLL and its VC runtime in this directory.
        // Full path plus these Windows flags exclude the working directory and PATH.
        let dll = unsafe {
            Library::load_with_flags(
                &dll_path,
                LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32,
            )
        }
        .map_err(|error| {
            format!("CODEC_RAW_LIBRARY: Nie można uruchomić dekodera RAW. Sprawdź pliki instalacji. ({error})")
        })?;

        // Function-pointer signatures match the official C API. The owning Library outlives them.
        macro_rules! function {
            ($name:literal) => {
                *unsafe { dll.get(concat!($name, "\0").as_bytes()) }.map_err(|error| {
                    format!(
                        "CODEC_RAW_ABI: Biblioteka RAW jest niezgodna z programem ({}: {error}).",
                        $name
                    )
                })?
            };
        }
        let version: unsafe extern "C" fn() -> c_int = function!("libraw_versionNumber");
        if unsafe { version() } != VERSION_0_22_3 {
            return Err(
                "CODEC_RAW_ABI: Zainstaluj dostarczoną wersję biblioteki LibRaw 0.22.3.".into(),
            );
        }
        Ok(Self {
            init: function!("libraw_init"),
            close: function!("libraw_close"),
            open_buffer: function!("libraw_open_buffer"),
            unpack_thumb: function!("libraw_unpack_thumb"),
            make_thumb: function!("libraw_dcraw_make_mem_thumb"),
            unpack: function!("libraw_unpack"),
            set_output_color: function!("libraw_set_output_color"),
            set_output_bps: function!("libraw_set_output_bps"),
            set_demosaic: function!("libraw_set_demosaic"),
            get_cam_mul: function!("libraw_get_cam_mul"),
            set_user_mul: function!("libraw_set_user_mul"),
            process: function!("libraw_dcraw_process"),
            make_image: function!("libraw_dcraw_make_mem_image"),
            clear_mem: function!("libraw_dcraw_clear_mem"),
            _dll: dll,
        })
    }
}

pub(super) struct RawFile<'a> {
    lib: &'static LibRaw,
    pointer: NonNull<RawDataPrefix>,
    _source: PhantomData<&'a [u8]>,
}

impl<'a> RawFile<'a> {
    pub(super) fn open(source: &'a [u8]) -> Result<Self, String> {
        let lib = LIBRAW
            .get_or_init(LibRaw::load)
            .as_ref()
            .map_err(Clone::clone)?;
        // A non-null handle is both owned and freed by this wrapper.
        let pointer = NonNull::new(unsafe { (lib.init)(0) })
            .ok_or("CODEC_RAW_MEMORY: Brakuje pamięci na uruchomienie dekodera RAW.")?;
        let file = Self {
            lib,
            pointer,
            _source: PhantomData,
        };
        // The library reads the immutable source buffer, which outlives its handle.
        let code =
            unsafe { (lib.open_buffer)(pointer.as_ptr(), source.as_ptr().cast(), source.len()) };
        check_code(
            code,
            "CODEC_RAW_HEADER",
            "Plik RAW jest uszkodzony lub aparat nie jest obsługiwany",
        )?;
        let sizes = file.sizes();
        check_dimensions(u32::from(sizes.raw_width), u32::from(sizes.raw_height))?;
        check_dimensions(u32::from(sizes.width), u32::from(sizes.height))?;
        Ok(file)
    }

    fn sizes(&self) -> &RawSizesPrefix {
        // libraw_data_t starts with the known ABI prefix, valid until another operation or close.
        unsafe { &self.pointer.as_ref().sizes }
    }

    pub(super) fn embedded(&self) -> Result<RgbImage, String> {
        let sizes = self.sizes();
        // The dcraw flip index mapping is published as the inverse mapping used by LibRaw's TIFF writer.
        let orientation = usize::try_from(sizes.flip)
            .ok()
            .and_then(|flip| [1, 2, 4, 3, 5, 8, 6, 7].get(flip).copied())
            .and_then(Orientation::from_exif)
            .ok_or("CODEC_RAW_PREVIEW_ORIENTATION: Podgląd nie ma rozpoznanej orientacji.")?;
        let frame = RawFrame {
            width: u32::from(sizes.width),
            height: u32::from(sizes.height),
            orientation,
        };
        let code = unsafe { (self.lib.unpack_thumb)(self.pointer.as_ptr()) };
        check_code(
            code,
            "CODEC_RAW_PREVIEW",
            "Nie udało się wczytać podglądu RAW",
        )?;
        let preview = self.read_memory(self.lib.make_thumb, "CODEC_RAW_PREVIEW")?;
        let header = preview.header();
        if header.kind != IMAGE_JPEG || u64::from(header.data_size) > MAX_JPEG_BYTES {
            return Err("CODEC_RAW_PREVIEW_TYPE: Osadzony podgląd JPEG nie jest dostępny.".into());
        }
        decode_jpeg(preview.bytes(), Some(frame))
    }

    pub(super) fn sensor(&self) -> Result<RgbImage, String> {
        // Full sensor interpolation holds large buffers. Keep at most one such decode in flight.
        let _slot = SENSOR_DECODING
            .lock()
            .unwrap_or_else(|error| error.into_inner());
        let raw = self.pointer.as_ptr();
        let code = unsafe { (self.lib.unpack)(raw) };
        check_code(
            code,
            "CODEC_RAW_UNPACK",
            "Nie udało się odczytać danych matrycy RAW",
        )?;
        // Native C API setters configure a quick demosaic and 8-bit sRGB.
        let code = unsafe {
            (self.lib.set_output_bps)(raw, 8);
            (self.lib.set_output_color)(raw, 1);
            (self.lib.set_demosaic)(raw, 0);
            let camera = [0, 1, 2, 3].map(|index| (self.lib.get_cam_mul)(raw, index));
            if camera[..3]
                .iter()
                .all(|gain| (0.001..=1000.0).contains(gain))
            {
                for (index, gain) in camera.into_iter().enumerate() {
                    let gain = if (0.001..=1000.0).contains(&gain) {
                        gain
                    } else {
                        camera[1]
                    };
                    (self.lib.set_user_mul)(raw, index as c_int, gain);
                }
            }
            (self.lib.process)(raw)
        };
        check_code(
            code,
            "CODEC_RAW_RENDER",
            "Nie udało się utworzyć obrazu z matrycy RAW",
        )?;
        let pixels = self.read_memory(self.lib.make_image, "CODEC_RAW_BITMAP")?;
        let header = pixels.header();
        let width = u32::from(header.width);
        let height = u32::from(header.height);
        check_dimensions(width, height)?;
        if header.kind != IMAGE_BITMAP
            || header.bits != 8
            || header.colors != RGB_CHANNELS
            || header.data_size != width * height * u32::from(RGB_CHANNELS)
        {
            return Err("CODEC_RAW_BITMAP: Dekoder zwrócił niekompletny obraz RAW.".into());
        }
        // LibRaw's memory image writer already applies the sensor's orientation.
        scale_bitmap(pixels.bytes(), width, height)
    }

    fn read_memory(&self, make: RawMemory, code: &str) -> Result<NativeImage, String> {
        let mut status = 0;
        let result = unsafe { make(self.pointer.as_ptr(), &mut status) };
        let owned = NonNull::new(result).map(|pointer| NativeImage {
            pointer,
            clear: self.lib.clear_mem,
        });
        check_code(status, code, "Nie udało się pobrać obrazu RAW z dekodera")?;
        owned.ok_or_else(|| format!("{code}: Dekoder RAW nie zwrócił obrazu."))
    }
}

impl Drop for RawFile<'_> {
    fn drop(&mut self) {
        unsafe { (self.lib.close)(self.pointer.as_ptr()) };
    }
}

struct NativeImage {
    pointer: NonNull<ProcessedImage>,
    clear: unsafe extern "C" fn(*mut ProcessedImage),
}

impl NativeImage {
    fn header(&self) -> &ProcessedImage {
        // Constructed only from non-null libraw_dcraw_make_mem_* results.
        unsafe { self.pointer.as_ref() }
    }

    fn bytes(&self) -> &[u8] {
        // The native variable-length tail is owned by this image. Callers verify data_size
        // against size limits and, for RGB bitmaps, the exact number of output pixels.
        unsafe {
            let data = ptr::addr_of!((*self.pointer.as_ptr()).data).cast::<u8>();
            std::slice::from_raw_parts(data, self.header().data_size as usize)
        }
    }
}

impl Drop for NativeImage {
    fn drop(&mut self) {
        unsafe { (self.clear)(self.pointer.as_ptr()) };
    }
}

fn check_code(status: c_int, code: &str, description: &str) -> Result<(), String> {
    if status == 0 {
        return Ok(());
    }
    Err(format!("{code}: {description}. (LibRaw {status})"))
}
