// SPDX-License-Identifier: GPL-3.0-only
// Task 1 verification: error model Display + request scope deadlines.

use redfruit_engine::error::EngineError;
use redfruit_engine::scope::RequestScope;
use std::time::Duration;

#[test]
fn rejection_keeps_code_and_description() {
    let msg = EngineError::UpstreamRejected { code: 10001 }.to_string();
    assert!(msg.contains("10001"), "display was: {msg}");
}

#[test]
fn empty_response_is_distinct_from_invalid_model() {
    let empty = EngineError::EmptyResponse.to_string();
    let invalid = EngineError::InvalidModel("x".to_string()).to_string();
    assert_ne!(empty, invalid);
}

#[test]
fn scope_cancel_and_timeout_return_typed_errors() {
    let scope = RequestScope::foreground();
    scope.cancel();
    assert!(matches!(scope.ensure_active(), Err(EngineError::Cancelled)));
    assert!(matches!(scope.remaining(), Err(EngineError::Cancelled)));

    let expired = RequestScope::with_timeout(Duration::from_millis(0));
    std::thread::sleep(Duration::from_millis(5));
    assert!(matches!(expired.remaining(), Err(EngineError::Timeout)));
    assert!(matches!(expired.ensure_active(), Err(EngineError::Timeout)));

    let live = RequestScope::with_timeout(Duration::from_secs(5));
    assert!(live.remaining().is_ok());
    assert!(live.ensure_active().is_ok());
}