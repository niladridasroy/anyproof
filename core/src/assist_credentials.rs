//! API keys stay in the host's Keychain. An HTTP provider asks for one through this callback at request time,
//! after the destination's consent check, and holds it only until that request ends.

use std::fmt;

#[derive(Debug, Clone, Copy, PartialEq, Eq, thiserror::Error, uniffi::Error)]
pub enum CredentialError {
    #[error("no credential stored for this provider")]
    Missing,
    #[error("credential store unavailable")]
    Unavailable,
}

impl From<uniffi::UnexpectedUniFFICallbackError> for CredentialError {
    fn from(_: uniffi::UnexpectedUniFFICallbackError) -> Self {
        CredentialError::Unavailable
    }
}

/// Implemented by the host over the Keychain. Called once per request, never cached by the core.
#[uniffi::export(with_foreign)]
pub trait CredentialSource: Send + Sync {
    fn credential(&self, provider_id: String) -> Result<String, CredentialError>;
}

/// A key held for one request. Never formatted, and overwritten when dropped.
pub struct RequestCredential(Vec<u8>);

impl RequestCredential {
    pub fn new(secret: String) -> Self {
        Self(secret.into_bytes())
    }

    pub fn expose(&self) -> &[u8] {
        &self.0
    }
}

impl fmt::Debug for RequestCredential {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str("RequestCredential(<redacted>)")
    }
}

impl Drop for RequestCredential {
    fn drop(&mut self) {
        for byte in self.0.iter_mut() {
            // Volatile so the compiler cannot elide a store to memory that is about to be freed.
            unsafe { std::ptr::write_volatile(byte, 0) };
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn debug_output_never_shows_the_key() {
        let credential = RequestCredential::new("sk-test-zvkcanary".into());
        assert_eq!(format!("{credential:?}"), "RequestCredential(<redacted>)");
        assert_eq!(credential.expose(), b"sk-test-zvkcanary");
    }
}
