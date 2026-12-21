use super::{Capturer, ComPtr, Display};
use std::{
    cell::{Cell, RefCell},
    io, mem, ptr,
    rc::{Rc, Weak},
};
use winapi::{
    shared::{
        dxgi::DXGI_ADAPTER_DESC1,
        dxgi1_2::IDXGIOutputDuplication,
        dxgi1_3::{IDXGIDevice3, IID_IDXGIDevice3},
        winerror::S_OK,
    },
    um::d3d11::{ID3D11Device, ID3D11DeviceContext},
};

type Slot = Cell<Option<IdleDevice>>;

// Unlike the capture service, a decoder can pass its single device directly
// to its replacement. No process-wide cache or frame reference is needed.
#[cfg(feature = "vram")]
pub(crate) struct DecoderDevice {
    device: ComPtr<ID3D11Device>,
}

#[cfg(feature = "vram")]
impl DecoderDevice {
    // The texture must be a live ID3D11Texture2D returned by hwcodec.
    pub(crate) unsafe fn from_texture(texture: *mut std::ffi::c_void) -> Option<Self> {
        let texture = texture.cast::<winapi::um::d3d11::ID3D11Texture2D>();
        let mut device = ptr::null_mut();
        // GetDevice returns a strong reference independent of the texture.
        texture.as_ref()?.GetDevice(&mut device);
        (!device.is_null()).then(|| Self {
            device: ComPtr(device),
        })
    }

    // Called only after the old decoder has been dropped. Release any bound
    // views before hwcodec creates the new decoder and its private surfaces.
    pub(crate) fn prepare(&self) -> Option<*mut std::ffi::c_void> {
        reset_context(&self.device).then_some(self.device.0.cast())
    }
}

fn reset_context(device: &ComPtr<ID3D11Device>) -> bool {
    unsafe {
        if device.is_null() || (*device.0).GetDeviceRemovedReason() != S_OK {
            return false;
        }
        let mut context = ptr::null_mut();
        (*device.0).GetImmediateContext(&mut context);
        let context = ComPtr(context);
        if context.is_null() {
            return false;
        }
        (*context.0).ClearState();
        // Flush after releasing the previous decoder or duplication, even
        // if no frame was acquired, to process deferred destruction.
        (*context.0).Flush();
        true
    }
}

thread_local! {
    // TLS destruction can run under the Windows loader lock. Only the service
    // scope on the stack may own an idle driver object.
    static CURRENT: RefCell<Weak<Slot>> = const { RefCell::new(Weak::new()) };
}

#[must_use]
pub struct DeviceScope {
    _idle: Rc<Slot>,
}

/// Keep at most one healthy NVIDIA device between runs on this monitor thread.
/// Each run must release its encoder before its capturer. Frame textures and
/// the duplication interface never move to the next run.
pub fn device_scope() -> DeviceScope {
    let idle = Rc::new(Cell::new(None));
    CURRENT.with(|current| current.replace(Rc::downgrade(&idle)));
    DeviceScope { _idle: idle }
}

struct IdleDevice {
    adapter: (i32, u32),
    device: ComPtr<ID3D11Device>,
}

fn adapter_id(desc: &DXGI_ADAPTER_DESC1) -> (i32, u32) {
    (desc.AdapterLuid.HighPart, desc.AdapterLuid.LowPart)
}

pub(super) struct Reused {
    pub device: ComPtr<ID3D11Device>,
    pub context: ComPtr<ID3D11DeviceContext>,
    pub duplication: ComPtr<IDXGIOutputDuplication>,
    pub desc: DXGI_ADAPTER_DESC1,
}

pub(super) fn take(display: &Display) -> Option<Reused> {
    let idle = CURRENT.with(|current| current.borrow().upgrade())?.take()?;
    if display.gdi || display.adapter.is_null() {
        return None;
    }
    unsafe {
        let mut desc = mem::zeroed();
        let device = idle.device;
        if (*display.adapter.0).GetDesc1(&mut desc) != S_OK
            || adapter_id(&desc) != idle.adapter
            || (*device.0).GetDeviceRemovedReason() != S_OK
        {
            return None;
        }
        let mut duplication = ptr::null_mut();
        let result = Capturer::duplicate_output(display, device.0, &mut duplication);
        let duplication = ComPtr(duplication);
        if result != S_OK || duplication.is_null() {
            // Drop the stale device before the normal fresh-device/GDI path.
            return None;
        }
        let mut context = ptr::null_mut();
        (*device.0).GetImmediateContext(&mut context);
        if context.is_null() {
            return None;
        }
        Some(Reused {
            device,
            context: ComPtr(context),
            duplication,
            desc,
        })
    }
}

#[derive(Default)]
pub(super) struct ReturnDevice {
    slot: Weak<Slot>,
    pending: Option<IdleDevice>,
}

impl ReturnDevice {
    pub fn new(desc: &DXGI_ADAPTER_DESC1) -> Self {
        // Repeated duplication with a new device can retain a pair of named
        // handles per restart with the NVIDIA capture overlay loaded.
        if desc.VendorId == 0x10de {
            Self {
                slot: CURRENT.with(|current| current.borrow().clone()),
                pending: None,
            }
        } else {
            Self::default()
        }
    }

    pub fn discard(&mut self) {
        self.slot = Weak::new();
    }

    pub fn check<T>(&mut self, result: io::Result<T>) -> io::Result<T> {
        if let Err(err) = &result {
            if !matches!(
                err.kind(),
                io::ErrorKind::TimedOut | io::ErrorKind::WouldBlock
            ) {
                self.discard();
            }
        }
        result
    }

    pub fn prepare(&mut self, device: &mut ComPtr<ID3D11Device>, desc: &DXGI_ADAPTER_DESC1) {
        if self.slot.strong_count() != 0 && !device.is_null() && !std::thread::panicking() {
            self.pending = Some(IdleDevice {
                adapter: adapter_id(desc),
                device: mem::replace(device, ComPtr(ptr::null_mut())),
            });
        }
    }
}

impl Drop for ReturnDevice {
    fn drop(&mut self) {
        let (Some(slot), Some(idle)) = (self.slot.upgrade(), self.pending.take()) else {
            return;
        };
        if !reset_context(&idle.device) {
            return;
        }
        unsafe {
            let device = idle.device.0;
            let mut dxgi: *mut IDXGIDevice3 = ptr::null_mut();
            if (*device).QueryInterface(&IID_IDXGIDevice3, &mut dxgi as *mut _ as _) == S_OK {
                let dxgi = ComPtr(dxgi);
                if !dxgi.is_null() {
                    (*dxgi.0).Trim();
                }
            }
        }
        slot.set(Some(idle));
    }
}
