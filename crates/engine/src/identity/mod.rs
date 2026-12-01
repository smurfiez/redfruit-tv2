// SPDX-License-Identifier: GPL-3.0-only
// Anonymous device identity + playback session recovery.
// Port of DeviceRegister.kt / PlaybackDeviceSession.kt (hongguoTV commit 101dc55).
// GPL-3.0-only.

pub mod device;
pub mod register;
pub mod session;

pub use device::Registered;
pub use session::{PlaybackDeviceSession, SessionProfile};
