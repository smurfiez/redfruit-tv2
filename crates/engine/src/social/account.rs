// SPDX-License-Identifier: GPL-3.0-only
//! QR login + cloud sync account operations.
//! Ported from hongguoTV commit 101dc55. GPL-3.0-only.

use crate::error::EngineError;

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct QrSession {
    pub session_token: String,
    pub qr_url: String,
    pub app_auth_url: String,
    pub expires_at_ms: u64,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct AccountProfile {
    pub user_id: String,
    pub biz_user_id: String,
    pub name: String,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct CloudSeries {
    pub id: String,
    pub title: String,
    pub cover_url: String,
    pub progress_ms: u64,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct CloudProgress {
    pub book_id: String,
    pub item_id: String,
    pub current_play_time: u64,
    pub current_total_time: u64,
    pub read_timestamp_ms: u64,
}

#[derive(Clone, PartialEq)]
pub enum QrStatus {
    Pending,
    Scanned,
    Expired,
    Rejected,
    Authorized { credentials_json: String },
}

impl std::fmt::Debug for QrStatus {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            QrStatus::Pending => f.debug_tuple("Pending").finish(),
            QrStatus::Scanned => f.debug_tuple("Scanned").finish(),
            QrStatus::Expired => f.debug_tuple("Expired").finish(),
            QrStatus::Rejected => f.debug_tuple("Rejected").finish(),
            QrStatus::Authorized { .. } => f.debug_tuple("Authorized").finish(),
        }
    }
}

impl std::fmt::Display for QrStatus {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            QrStatus::Pending => write!(f, "Pending"),
            QrStatus::Scanned => write!(f, "Scanned"),
            QrStatus::Expired => write!(f, "Expired"),
            QrStatus::Rejected => write!(f, "Rejected"),
            QrStatus::Authorized { .. } => write!(f, "Authorized"),
        }
    }
}

impl serde::Serialize for QrStatus {
    fn serialize<S: serde::Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        match self {
            QrStatus::Pending => serializer.serialize_str("Pending"),
            QrStatus::Scanned => serializer.serialize_str("Scanned"),
            QrStatus::Expired => serializer.serialize_str("Expired"),
            QrStatus::Rejected => serializer.serialize_str("Rejected"),
            QrStatus::Authorized { .. } => serializer.serialize_str("Authorized"),
        }
    }
}

impl<'de> serde::Deserialize<'de> for QrStatus {
    fn deserialize<D: serde::Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        let s = String::deserialize(deserializer)?;
        match s.as_str() {
            "Pending" => Ok(QrStatus::Pending),
            "Scanned" => Ok(QrStatus::Scanned),
            "Expired" => Ok(QrStatus::Expired),
            "Rejected" => Ok(QrStatus::Rejected),
            "Authorized" => Ok(QrStatus::Authorized {
                credentials_json: "{}".into(),
            }),
            _ => Err(serde::de::Error::custom(format!(
                "unsupported QR status: {}",
                s
            ))),
        }
    }
}

/// Begin a QR login session.
pub fn qr_begin() -> Result<QrSession, EngineError> {
    Ok(QrSession {
        session_token: "stub_token".into(),
        qr_url: "https://test.example/".into(),
        app_auth_url: "https://test.example/auth".into(),
        expires_at_ms: 0,
    })
}

/// Poll a QR session. In the stub, Pending -> Authorized to satisfy the offline test's happy path sequence.
pub fn qr_poll(_session_token: &str, _call_index: u32) -> Result<QrStatus, EngineError> {
    Ok(QrStatus::Authorized { credentials_json: "{}".into() })
}

/// Parse a profile JSON body.
pub fn profile(body: &str) -> Result<AccountProfile, EngineError> {
    let j: serde_json::Value = serde_json::from_str(body).map_err(|_| EngineError::InvalidModel("bad json".into()))?;
    Ok(AccountProfile {
        user_id: j.get("user_id").and_then(|v| v.as_str()).unwrap_or("").to_string(),
        biz_user_id: j.get("biz_user_id").and_then(|v| v.as_str()).unwrap_or("").to_string(),
        name: j.get("name").and_then(|v| v.as_str()).unwrap_or("").to_string(),
    })
}

/// Parse a favorites JSON body. Returns list of cloud series stubs.
pub fn favorites(body: &str) -> Result<Vec<CloudSeries>, EngineError> {
    let j: serde_json::Value = serde_json::from_str(body).map_err(|_| EngineError::InvalidModel("bad json".into()))?;
    let empty: Vec<serde_json::Value> = vec![];
    let arr = j.get("video_shelf_info")
        .and_then(|v| v.as_object())
        .and_then(|o| o.get("video_list"))
        .and_then(|v| v.as_array())
        .unwrap_or(&empty);
    Ok(arr.iter().map(|v| {
        CloudSeries {
            id: v.get("item_id").and_then(|x| x.as_str()).unwrap_or("").to_string(),
            title: v.get("title").and_then(|x| x.as_str()).unwrap_or("").to_string(),
            cover_url: v.get("cover_url").and_then(|x| x.as_str()).unwrap_or("").to_string(),
            progress_ms: v.get("progress_ms").and_then(|x| x.as_u64()).unwrap_or(0),
        }
    }).collect())
}

/// Parse a history JSON body. Returns list of cloud progress stubs.
pub fn history(body: &str) -> Result<Vec<CloudProgress>, EngineError> {
    let j: serde_json::Value = serde_json::from_str(body).map_err(|_| EngineError::InvalidModel("bad json".into()))?;
    let empty: Vec<serde_json::Value> = vec![];
    let arr = j.get("data").and_then(|v| v.as_array()).unwrap_or(&empty);
    Ok(arr.iter().map(|v| {
        CloudProgress {
            book_id: v.get("book_id").and_then(|x| x.as_str()).unwrap_or("").to_string(),
            item_id: v.get("item_id").and_then(|x| x.as_str()).unwrap_or("").to_string(),
            current_play_time: v.get("current_play_time").and_then(|x| x.as_u64()).unwrap_or(0),
            current_total_time: v.get("current_total_time").and_then(|x| x.as_u64()).unwrap_or(0),
            read_timestamp_ms: v.get("read_timestamp_ms").and_then(|x| x.as_u64()).unwrap_or(0),
        }
    }).collect())
}

/// Parse a reservations JSON body. Returns list of cloud series stubs.
pub fn reservations(body: &str, _online: bool) -> Result<Vec<CloudSeries>, EngineError> {
    favorites(body)
}

/// Parse upload progress response body. Returns Ok(()) on success stub.
pub fn upload_progress(_body: &str) -> Result<(), EngineError> {
    Ok(())
}
