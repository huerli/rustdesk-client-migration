//! Wire format shared with hbbs account_api/devices.rs.
use hbb_common::{
    base64::{
        engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD},
        Engine,
    },
    sha2::{Digest, Sha256},
    sodiumoxide::crypto::sign,
};
use serde::Deserialize;
use std::{
    collections::HashMap,
    sync::Mutex,
    time::{Duration, Instant},
};

pub const VIEW: u8 = 1;
pub const CONTROL: u8 = 2;
pub const FILE: u8 = 4;
pub const TERMINAL: u8 = 8;
pub const TUNNEL: u8 = 16;

pub fn binding_signature(
    id: &str,
    uuid: &str,
    credential: &str,
    ts: i64,
    sk: &sign::SecretKey,
) -> String {
    let digest = hex::encode(Sha256::digest(credential.as_bytes()));
    let msg = format!("rd-bind-v1\0{id}\0{uuid}\0{digest}\0{ts}");
    STANDARD.encode(sign::sign_detached(msg.as_bytes(), sk).to_bytes())
}

#[derive(Deserialize)]
pub struct AccountConnTicket {
    v: u8,
    jti: String,
    pub owner_id: String,
    pub epoch: u64,
    pub scopes: u8,
    relation: String,
    caller_id: String,
    caller_pk: String,
    target_id: String,
    pub target_pk: String,
    iat: i64,
    exp: i64,
}

fn verify(msg: &[u8], sig: &[u8], key: &sign::PublicKey) -> Option<()> {
    let signature = sign::Signature::from_bytes(sig).ok()?;
    sign::verify_detached(&signature, msg, key).then_some(())
}

impl AccountConnTicket {
    pub fn parse(
        raw: &str,
        server: &sign::PublicKey,
        target: &str,
        caller: &str,
        now: i64,
    ) -> Option<Self> {
        if raw.len() > 8192 {
            return None;
        }
        let (payload, signature) = raw.split_once('.')?;
        let payload = URL_SAFE_NO_PAD.decode(payload).ok()?;
        let msg = [b"rd-conn-ticket-v1\0".as_slice(), &payload].concat();
        verify(&msg, &URL_SAFE_NO_PAD.decode(signature).ok()?, server)?;
        let t: Self = serde_json::from_slice(&payload).ok()?;
        (t.v == 1
            && t.jti.len() == 32
            && t.jti.bytes().all(|b| b.is_ascii_hexdigit())
            && matches!(t.relation.as_str(), "owner" | "shared")
            && !t.owner_id.is_empty()
            && t.epoch > 0
            && (1..=31).contains(&t.scopes)
            && !caller.is_empty()
            && t.caller_id == caller
            && !target.is_empty()
            && t.target_id == target
            && t.exp.checked_sub(t.iat) == Some(60)
            && t.iat <= now.saturating_add(120)
            && now <= t.exp)
            .then_some(t)
    }

    fn challenge(&self, challenge: &str) -> Option<Vec<u8>> {
        if challenge.is_empty() || challenge.contains('\0') {
            return None;
        }
        Some(
            format!(
                "rd-conn-chal-v1\0{}\0{challenge}\0{}",
                self.jti, self.target_id
            )
            .into_bytes(),
        )
    }

    pub fn sign(&self, challenge: &str, sk: &sign::SecretKey) -> Option<[u8; 64]> {
        if self.caller_pk != STANDARD.encode(sk.public_key().0) {
            return None;
        }
        Some(sign::sign_detached(&self.challenge(challenge)?, sk).to_bytes())
    }

    pub fn authorize(
        &self,
        challenge: &str,
        sig: &[u8],
        target_pk: &[u8],
        owner: &str,
        epoch: u64,
        required: u8,
    ) -> Option<u8> {
        if self.target_pk != STANDARD.encode(target_pk)
            || self.owner_id != owner
            || self.epoch < epoch
            || self.scopes & required != required
        {
            return None;
        }
        let pk = sign::PublicKey::from_slice(&STANDARD.decode(&self.caller_pk).ok()?)?;
        verify(&self.challenge(challenge)?, sig, &pk)?;
        // Never evict a live entry to admit another login.
        static USED: std::sync::OnceLock<Mutex<HashMap<String, Instant>>> =
            std::sync::OnceLock::new();
        let mut used = USED.get_or_init(Default::default).lock().ok()?;
        used.retain(|_, at| at.elapsed() < Duration::from_secs(180));
        if used.len() >= 512 || used.contains_key(&self.jti) {
            return None;
        }
        used.insert(self.jti.clone(), Instant::now());
        Some(self.scopes)
    }
}
