//! NetRunner gateway channel, version 1 (`nr-gateway/1`): the Rust port of
//! `LLM/Backends/Remote/GatewayChannel.swift`. `Docs/GATEWAY_CHANNEL.md` is the specification.
//!
//! The TypeScript reference `src/contracts/channel.ts` implements the same algorithm and passes
//! the Swift vectors. The tests at the bottom of this file check the same vectors.
//!
//! HPKE (RFC 9180) auth mode, DHKEM(P-256, HKDF-SHA256), HKDF-SHA256, AES-256-GCM through the
//! `hpke` crate; response frames are AES-256-GCM under the HPKE-exported response key.

use aes_gcm::aead::{Aead, KeyInit, Payload};
use aes_gcm::{Aes256Gcm, Nonce};
use base64::engine::general_purpose::STANDARD as B64;
use base64::Engine;
use hpke::aead::AesGcm256;
use hpke::kdf::HkdfSha256;
use hpke::kem::DhP256HkdfSha256;
use hpke::{Deserializable, Kem as _, OpModeR, OpModeS, Serializable};
use rand_core::{OsRng, RngCore};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

type Kem = DhP256HkdfSha256;
pub type PublicKey = <Kem as hpke::Kem>::PublicKey;
pub type PrivateKey = <Kem as hpke::Kem>::PrivateKey;
type EncappedKey = <Kem as hpke::Kem>::EncappedKey;

pub const VERSION: &str = "nr-gateway/1";
pub const MAX_CLOCK_SKEW_S: i64 = 120;
/// A device credential is valid this long after pairing or its last rotation.
pub const CREDENTIAL_LIFETIME_S: i64 = 30 * 24 * 3600;
/// Clients rotate their key once less than this much lifetime is left.
pub const ROTATE_WITHIN_S: i64 = 7 * 24 * 3600;
pub const MAX_FRAME: usize = 1 << 20;
pub const SEALED_CONTENT_TYPE: &str = "application/vnd.netrunner.sealed";
pub const FRAMED_CONTENT_TYPE: &str = "application/vnd.netrunner.frames";
pub const CREDENTIAL_PREFIX: &str = "nrk1:";
const RESPONSE_CONTEXT: &[u8] = b"nr-response/1";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Failure {
    Malformed,
    Authentication,
    TooLarge,
    Truncated,
}

impl std::fmt::Display for Failure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(match self {
            Failure::Malformed => "malformed",
            Failure::Authentication => "authentication",
            Failure::TooLarge => "too large",
            Failure::Truncated => "truncated",
        })
    }
}

pub fn info(mac_id: &str, device_id: &str) -> Vec<u8> {
    format!("{VERSION}|{mac_id}|{device_id}").into_bytes()
}

// ---------------------------------------------------------------------------------------
// Keys: public keys are x9.63 uncompressed points (65 bytes), base64; private keys the raw
// 32-byte scalar (CryptoKit `rawRepresentation`).

pub fn generate_private_key() -> (PrivateKey, PublicKey) {
    Kem::gen_keypair()
}

pub fn private_key_from_scalar(scalar: &[u8]) -> Result<PrivateKey, Failure> {
    if scalar.len() != 32 {
        return Err(Failure::Malformed);
    }
    PrivateKey::from_bytes(scalar).map_err(|_| Failure::Malformed)
}

pub fn public_of(key: &PrivateKey) -> PublicKey {
    Kem::sk_to_pk(key)
}

pub fn public_raw(key: &PublicKey) -> Vec<u8> {
    key.to_bytes().to_vec()
}

pub fn scalar_of(key: &PrivateKey) -> Vec<u8> {
    key.to_bytes().to_vec()
}

pub fn encode_public_key(key: &PublicKey) -> String {
    B64.encode(key.to_bytes())
}

/// `GatewayChannel.publicKey(_:)`: base64, 65 bytes, a point on P-256.
pub fn decode_public_key(text: &str) -> Result<PublicKey, Failure> {
    let raw = B64.decode(text).map_err(|_| Failure::Malformed)?;
    if raw.len() != 65 || raw[0] != 4 {
        return Err(Failure::Malformed);
    }
    PublicKey::from_bytes(&raw).map_err(|_| Failure::Malformed)
}

pub fn random_bytes<const N: usize>() -> [u8; N] {
    let mut out = [0u8; N];
    OsRng.fill_bytes(&mut out);
    out
}

// ---------------------------------------------------------------------------------------
// Pairing

fn length_prefixed(out: &mut Vec<u8>, data: &[u8]) {
    out.extend_from_slice(&(data.len() as u32).to_be_bytes());
    out.extend_from_slice(data);
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// What the device sends before it learns anything about the Mac.
pub fn commitment(device_public_key: &[u8], device_nonce: &[u8]) -> String {
    let mut m = b"nr-pair-commit/1".to_vec();
    length_prefixed(&mut m, device_public_key);
    length_prefixed(&mut m, device_nonce);
    hex(&Sha256::digest(&m))
}

/// The 6-digit code both screens show.
pub fn comparison_code(mac_id: &str, mac_public_key: &[u8], device_public_key: &[u8], device_nonce: &[u8], mac_nonce: &[u8]) -> String {
    let mut m = b"nr-pair-code/1".to_vec();
    length_prefixed(&mut m, mac_id.as_bytes());
    length_prefixed(&mut m, mac_public_key);
    length_prefixed(&mut m, device_public_key);
    length_prefixed(&mut m, device_nonce);
    length_prefixed(&mut m, mac_nonce);
    let d = Sha256::digest(&m);
    let value = u32::from_be_bytes([d[0], d[1], d[2], d[3]]) % 1_000_000;
    format!("{value:06}")
}

/// H1: the code the owner typed equals the code this device computed (constant time).
pub fn code_confirmed(expected: &str, typed: &str) -> bool {
    let clean: String = typed.chars().filter(|c| !c.is_whitespace()).collect();
    if clean.len() != 6 || !clean.bytes().all(|b| b.is_ascii_digit()) || expected.len() != 6 {
        return false;
    }
    clean.bytes().zip(expected.bytes()).fold(0u8, |acc, (a, b)| acc | (a ^ b)) == 0
}

// ---------------------------------------------------------------------------------------
// Requests

/// The sealed plaintext. `body` is base64 (Swift `Data` in JSON), absent when there is none.
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Eq)]
pub struct Envelope {
    pub method: String,
    pub path: String,
    pub time: i64,
    pub nonce: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub body: Option<String>,
}

pub fn now_seconds() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0)
}

pub fn make_envelope(method: &str, path: &str, body: Option<&[u8]>, now: i64) -> Envelope {
    Envelope {
        method: method.to_string(),
        path: path.to_string(),
        time: now,
        nonce: B64.encode(random_bytes::<16>()),
        body: body.map(|b| B64.encode(b)),
    }
}

pub struct Sealed {
    pub wire: Vec<u8>,
    pub response_key: [u8; 32],
}

/// Client side: seal one request for the paired Mac (`GatewayChannel.seal`).
pub fn seal(envelope: &Envelope, mac_key: &PublicKey, device_key: &PrivateKey, mac_id: &str, device_id: &str) -> Result<Sealed, Failure> {
    let mode = OpModeS::Auth((device_key.clone(), public_of(device_key)));
    let (enc, mut ctx) = hpke::setup_sender::<AesGcm256, HkdfSha256, Kem>(&mode, mac_key, &info(mac_id, device_id))
        .map_err(|_| Failure::Authentication)?;
    let plaintext = serde_json::to_vec(envelope).map_err(|_| Failure::Malformed)?;
    let ciphertext = ctx.seal(&plaintext, device_id.as_bytes()).map_err(|_| Failure::Authentication)?;
    let mut response_key = [0u8; 32];
    ctx.export(RESPONSE_CONTEXT, &mut response_key).map_err(|_| Failure::Authentication)?;
    let enc = enc.to_bytes();
    let mut wire = Vec::with_capacity(2 + enc.len() + ciphertext.len());
    wire.extend_from_slice(&(enc.len() as u16).to_be_bytes());
    wire.extend_from_slice(&enc);
    wire.extend_from_slice(&ciphertext);
    Ok(Sealed { wire, response_key })
}

/// Gateway side (`GatewayChannel.open`). The desktop never acts as a gateway; this exists for
/// the vector tests.
#[allow(dead_code)]
pub fn open(wire: &[u8], mac_key: &PrivateKey, device_key: &PublicKey, mac_id: &str, device_id: &str) -> Result<(Envelope, [u8; 32]), Failure> {
    if wire.len() <= 2 {
        return Err(Failure::Malformed);
    }
    let enc_len = u16::from_be_bytes([wire[0], wire[1]]) as usize;
    if enc_len == 0 || wire.len() <= 2 + enc_len + 16 {
        return Err(Failure::Malformed);
    }
    let enc = EncappedKey::from_bytes(&wire[2..2 + enc_len]).map_err(|_| Failure::Authentication)?;
    let mut ctx = hpke::setup_receiver::<AesGcm256, HkdfSha256, Kem>(&OpModeR::Auth(device_key.clone()), mac_key, &enc, &info(mac_id, device_id))
        .map_err(|_| Failure::Authentication)?;
    let plaintext = ctx.open(&wire[2 + enc_len..], device_id.as_bytes()).map_err(|_| Failure::Authentication)?;
    let mut response_key = [0u8; 32];
    ctx.export(RESPONSE_CONTEXT, &mut response_key).map_err(|_| Failure::Authentication)?;
    let envelope: Envelope = serde_json::from_slice(&plaintext).map_err(|_| Failure::Malformed)?;
    Ok((envelope, response_key))
}

// ---------------------------------------------------------------------------------------
// Response frames: 4-byte length || final flag || AES-256-GCM ciphertext || 16-byte tag.

#[derive(Deserialize, Serialize, Debug, Clone, PartialEq, Eq)]
pub struct ResponseHead {
    pub status: u16,
    #[serde(rename = "contentType")]
    pub content_type: String,
}

fn frame_nonce(sequence: u64) -> [u8; 12] {
    // Four zero bytes, then the sequence. The nonce changes with every frame.
    let mut nonce = Vec::with_capacity(12);
    nonce.resize(4, 0);
    nonce.extend_from_slice(&sequence.to_be_bytes());
    nonce.try_into().expect("a frame nonce is 12 bytes")
}

fn frame_aad(sequence: u64, final_frame: bool) -> Vec<u8> {
    let mut a = b"nr-frame/1".to_vec();
    a.extend_from_slice(&sequence.to_be_bytes());
    a.push(final_frame as u8);
    a
}

/// Gateway side of the frames; used by the vector tests only.
#[allow(dead_code)]
pub struct FrameSealer {
    cipher: Aes256Gcm,
    sequence: u64,
    finished: bool,
}

#[allow(dead_code)]
impl FrameSealer {
    pub fn new(key: &[u8; 32]) -> Self {
        Self { cipher: Aes256Gcm::new_from_slice(key).expect("32-byte key"), sequence: 0, finished: false }
    }

    pub fn seal(&mut self, chunk: &[u8], final_frame: bool) -> Result<Vec<u8>, Failure> {
        if self.finished || chunk.len() > MAX_FRAME {
            return Err(Failure::TooLarge);
        }
        let aad = frame_aad(self.sequence, final_frame);
        let sealed = self
            .cipher
            .encrypt(Nonce::from_slice(&frame_nonce(self.sequence)), Payload { msg: chunk, aad: &aad })
            .map_err(|_| Failure::Authentication)?;
        self.sequence += 1;
        self.finished = final_frame;
        let mut out = ((sealed.len() + 1) as u32).to_be_bytes().to_vec();
        out.push(final_frame as u8);
        out.extend_from_slice(&sealed);
        Ok(out)
    }
}

/// Client side: reassembles and authenticates frames, in order, until the final one.
pub struct FrameOpener {
    cipher: Aes256Gcm,
    sequence: u64,
    finished: bool,
    buffer: Vec<u8>,
}

impl FrameOpener {
    pub fn new(key: &[u8; 32]) -> Self {
        Self { cipher: Aes256Gcm::new_from_slice(key).expect("32-byte key"), sequence: 0, finished: false, buffer: Vec::new() }
    }

    /// Feed received bytes; returns the plaintext of every frame completed by them.
    pub fn feed(&mut self, data: &[u8]) -> Result<Vec<Vec<u8>>, Failure> {
        if self.finished && !data.is_empty() {
            return Err(Failure::Malformed);
        }
        self.buffer.extend_from_slice(data);
        let mut out = Vec::new();
        while self.buffer.len() >= 4 {
            let length = u32::from_be_bytes([self.buffer[0], self.buffer[1], self.buffer[2], self.buffer[3]]) as usize;
            if !(17..=MAX_FRAME + 17).contains(&length) {
                return Err(Failure::Malformed);
            }
            if self.buffer.len() < 4 + length {
                break;
            }
            let frame: Vec<u8> = self.buffer.drain(..4 + length).skip(4).collect();
            let final_frame = frame[0] == 1;
            let aad = frame_aad(self.sequence, final_frame);
            let plain = self
                .cipher
                .decrypt(Nonce::from_slice(&frame_nonce(self.sequence)), Payload { msg: &frame[1..], aad: &aad })
                .map_err(|_| Failure::Authentication)?;
            out.push(plain);
            self.sequence += 1;
            if final_frame {
                self.finished = true;
                if !self.buffer.is_empty() {
                    return Err(Failure::Malformed);
                }
                break;
            }
        }
        Ok(out)
    }

    /// Call when the connection ends: a response that never sent its final frame was cut short.
    pub fn finish(&self) -> Result<(), Failure> {
        if self.finished {
            Ok(())
        } else {
            Err(Failure::Truncated)
        }
    }
}

// ---------------------------------------------------------------------------------------
// Credentials (`GatewayCredentials`)

#[derive(Clone)]
pub struct Credentials {
    pub mac_id: String,
    pub device_id: String,
    pub mac_public_key: PublicKey,
    pub device_key: PrivateKey,
    /// Unix seconds.
    pub expires_at: i64,
}

impl Credentials {
    pub fn needs_rotation(&self, now: i64) -> bool {
        self.expires_at - now < ROTATE_WITHIN_S
    }

    pub fn expired(&self, now: i64) -> bool {
        self.expires_at - now <= 0
    }

    /// `GatewayCredentials.encoded()`: "nrk1:" + base64 of sorted-key JSON written the way
    /// Foundation's JSONSerialization writes it (no spaces, "/" escaped as "\/").
    pub fn encoded(&self) -> String {
        let mut fields = std::collections::BTreeMap::new();
        fields.insert("device_id", serde_json::Value::from(self.device_id.clone()));
        fields.insert("device_private_key", serde_json::Value::from(B64.encode(scalar_of(&self.device_key))));
        fields.insert("expires_at", serde_json::Value::from(self.expires_at));
        fields.insert("mac_id", serde_json::Value::from(self.mac_id.clone()));
        fields.insert("mac_public_key", serde_json::Value::from(encode_public_key(&self.mac_public_key)));
        let json = serde_json::to_string(&fields).unwrap_or_default().replace('/', "\\/");
        format!("{CREDENTIAL_PREFIX}{}", B64.encode(json))
    }

    /// None for anything that is not a channel-v1 credential, such as a pre-v1 bearer token.
    pub fn decode(encoded: &str) -> Option<Self> {
        let rest = encoded.trim().strip_prefix(CREDENTIAL_PREFIX)?;
        let raw = B64.decode(rest).ok()?;
        let j: serde_json::Value = serde_json::from_slice(&raw).ok()?;
        let scalar = B64.decode(j.get("device_private_key")?.as_str()?).ok()?;
        Some(Self {
            mac_id: j.get("mac_id")?.as_str()?.to_string(),
            device_id: j.get("device_id")?.as_str()?.to_string(),
            mac_public_key: decode_public_key(j.get("mac_public_key")?.as_str()?).ok()?,
            device_key: private_key_from_scalar(&scalar).ok()?,
            expires_at: j.get("expires_at")?.as_f64()? as i64,
        })
    }
}

#[cfg(test)]
fn vector_key(fill: u8) -> [u8; 32] {
    std::array::from_fn(|_| fill)
}

#[cfg(test)]
mod tests {
    //! The fixed vectors of Docs/GATEWAY_CHANNEL.md (recorded by the Swift reference,
    //! Tests/NetRunnerStandalone/GatewayChannelTests.swift), also checked by channel.test.ts.
    use super::*;

    const MAC_PUBLIC: &str = "BAIX5hfwtkQ5KCePlpmeaaI6TywVK99tbN9m5bgCgtTtGUp968uXcS0t2jyoWqh2Wlb0X8dYWZZS8ol8ZTBuV5Q=";
    const DEVICE_PUBLIC: &str = "BNZak5d8qj0bCBhS/1ennkZfFmBXcwS66tUF3TpIWJzzUBheiVNy32Ih6joTdVfkc/3bZ1XwW9UHw8Uz/OnJEoU=";
    const RECORDED: &str = "AEEE1+wgemPPMUTa5IQ96/KEW2FfowkaUUNbORiGI5DMjKB4n5uIzdZUEtAok5y3eNKWEvIQVfvtQc2Xl+0sUpqhH3F13R3xCndF10B3dxThH/mJkiAUqSlBavFMaJ+cY6ZeYejithrYkkkYLP/torm9CaU5TzjF07mmpvqzFvabVesg8FZQX8eEGcwS0Mt/2kmlGbhBDkkx2dd4+MKwkbLp3E2HW1adDIzeYaA=";

    fn keys() -> (PrivateKey, PrivateKey) {
        (private_key_from_scalar(&[0x11; 32]).unwrap(), private_key_from_scalar(&[0x22; 32]).unwrap())
    }

    #[test]
    fn public_keys_commitment_and_code() {
        let (mac, device) = keys();
        assert_eq!(encode_public_key(&public_of(&mac)), MAC_PUBLIC);
        assert_eq!(encode_public_key(&public_of(&device)), DEVICE_PUBLIC);
        let d = public_raw(&public_of(&device));
        assert_eq!(commitment(&d, &[0x33; 16]), "b12704ced1a024978bc90ba3c76119a7d914621e883a661f4d51a3a87ea70c5a");
        assert_eq!(comparison_code("mac-vector", &public_raw(&public_of(&mac)), &d, &[0x33; 16], &[0x44; 16]), "929299");
    }

    #[test]
    fn opens_the_recorded_request() {
        let (mac, device) = keys();
        let (env, key) = open(&B64.decode(RECORDED).unwrap(), &mac, &public_of(&device), "mac-vector", "device-vector").unwrap();
        assert_eq!(env, Envelope { method: "GET".into(), path: "/v1/hello".into(), time: 1_800_000_000, nonce: "AAAAAAAAAAAAAAAAAAAAAA==".into(), body: None });
        assert_eq!(B64.encode(key), "qnTnYhjOhusMyaBrB6y+JCnqLDtJO6Sa7UaSQU5Pfo4=");
        assert!(open(&B64.decode(RECORDED).unwrap(), &mac, &public_of(&device), "mac-vector", "device-other").is_err());
    }

    #[test]
    fn frames_match_swift() {
        let mut s = FrameSealer::new(&vector_key(0x55));
        let f0 = s.seal(b"head", false).unwrap();
        let f1 = s.seal(b"", true).unwrap();
        assert_eq!(B64.encode(&f0), "AAAAFQABGNlXB4l1fzHkCtHkziQ1rwmhEQ==");
        assert_eq!(B64.encode(&f1), "AAAAEQEfOuicPlTXiB5j5faeDBQ8");
        let mut o = FrameOpener::new(&vector_key(0x55));
        let mut all = f0.clone();
        all.extend_from_slice(&f1);
        let mut frames = Vec::new();
        for b in &all {
            frames.extend(o.feed(&[*b]).unwrap());
        }
        assert_eq!(frames, vec![b"head".to_vec(), Vec::new()]);
        assert!(o.finish().is_ok());
        let mut cut = FrameOpener::new(&vector_key(0x55));
        cut.feed(&f0).unwrap();
        assert_eq!(cut.finish(), Err(Failure::Truncated));
        assert_eq!(FrameOpener::new(&vector_key(0x56)).feed(&f0), Err(Failure::Authentication));
    }

    #[test]
    fn seal_round_trip_and_bindings() {
        let (mac, mac_pub) = generate_private_key();
        let (device, device_pub) = generate_private_key();
        let env = make_envelope("POST", "/v1/chat/completions", Some(b"{\"x\":1}"), now_seconds());
        let sealed = seal(&env, &mac_pub, &device, "M1", "D1").unwrap();
        assert_eq!(&sealed.wire[..2], &[0, 65]);
        let (opened, key) = open(&sealed.wire, &mac, &device_pub, "M1", "D1").unwrap();
        assert_eq!(opened, env);
        assert_eq!(key, sealed.response_key);
        assert!(open(&sealed.wire, &mac, &device_pub, "M1", "D2").is_err());
        let (_, other_pub) = generate_private_key();
        assert!(open(&sealed.wire, &mac, &other_pub, "M1", "D1").is_err());
    }

    #[test]
    fn credentials_vector_and_legacy() {
        let (mac, device) = keys();
        let c = Credentials { mac_id: "mac-vector".into(), device_id: "device-vector".into(), mac_public_key: public_of(&mac), device_key: device, expires_at: 1_800_000_000 };
        let json = "{\"device_id\":\"device-vector\",\"device_private_key\":\"IiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiI=\",\"expires_at\":1800000000,\"mac_id\":\"mac-vector\",\"mac_public_key\":\"BAIX5hfwtkQ5KCePlpmeaaI6TywVK99tbN9m5bgCgtTtGUp968uXcS0t2jyoWqh2Wlb0X8dYWZZS8ol8ZTBuV5Q=\"}";
        assert_eq!(c.encoded(), format!("nrk1:{}", B64.encode(json)));
        let back = Credentials::decode(&c.encoded()).unwrap();
        assert_eq!(back.device_id, "device-vector");
        assert_eq!(scalar_of(&back.device_key), vec![0x22; 32]);
        assert!(Credentials::decode("0123456789abcdef0123456789abcdef").is_none());
        assert!(c.needs_rotation(1_800_000_000 - 3 * 86400));
        assert!(!c.needs_rotation(1_800_000_000 - 20 * 86400));
        assert!(c.expired(1_800_000_000));
    }

    #[test]
    fn typed_code() {
        assert!(code_confirmed("929299", "929 299"));
        assert!(!code_confirmed("929299", "929298"));
        assert!(!code_confirmed("929299", ""));
    }
}
