// SPDX-License-Identifier: GPL-3.0-only
// Request deadline + cancellation scope.
// Ported from hongguoTV commit 101dc55 (RequestScope.kt, ContentRepository.kt:989
// — foreground 8s / speculative 2s). GPL-3.0-only.

use crate::error::EngineError;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;
use tokio::time::Instant;

/// Foreground requests get 8s, speculative prefetch gets 2s (ContentRepository.kt:989).
const FOREGROUND_DEADLINE: Duration = Duration::from_secs(8);
const SPECULATIVE_DEADLINE: Duration = Duration::from_secs(2);

/// A cloneable deadline + cancellation handle shared across a request's sub-operations.
#[derive(Clone)]
pub struct RequestScope {
    deadline: Instant,
    cancelled: Arc<AtomicBool>,
}

impl RequestScope {
    /// 8 second deadline (matches ContentRepository.kt:989).
    pub fn foreground() -> Self {
        Self::with_timeout(FOREGROUND_DEADLINE)
    }

    /// 2 second deadline (matches ContentRepository.kt:989).
    pub fn speculative() -> Self {
        Self::with_timeout(SPECULATIVE_DEADLINE)
    }

    pub fn with_timeout(dur: Duration) -> Self {
        Self {
            deadline: Instant::now() + dur,
            cancelled: Arc::new(AtomicBool::new(false)),
        }
    }

    /// Mark this scope (and every clone) cancelled.
    pub fn cancel(&self) {
        self.cancelled.store(true, Ordering::SeqCst);
    }

    /// Remaining time until the deadline, or a typed error if cancelled/expired.
    pub fn remaining(&self) -> Result<Duration, EngineError> {
        if self.cancelled.load(Ordering::SeqCst) {
            return Err(EngineError::Cancelled);
        }
        let now = Instant::now();
        if now >= self.deadline {
            return Err(EngineError::Timeout);
        }
        Ok(self.deadline - now)
    }

    /// Ensure the scope is still live (not cancelled, not expired).
    pub fn ensure_active(&self) -> Result<(), EngineError> {
        self.remaining().map(|_| ())
    }
}