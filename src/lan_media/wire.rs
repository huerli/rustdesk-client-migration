//! Only typed video and audio payloads go over DATAGRAM. Control messages
//! cannot enter the session dispatcher through this decoder.
use base::message_proto::{AudioFrame, Message, VideoFrame};
use hbb_common::{
    anyhow::{ensure, Result},
    bytes::{Buf, BufMut, Bytes, BytesMut},
    protobuf::Message as _,
    tokio::time::Instant,
};
use std::{collections::BTreeMap, time::Duration};

const DATA: u8 = 1;
const XOR: u8 = 2;
const AUDIO: u8 = 3;
const WATERMARK: u8 = 4;
const HEADER: usize = 1 + 8 + 4 + 2;
const SHARD: usize = 1100;
pub(super) const GROUP: usize = 8;
pub(super) const DATAGRAM: usize = HEADER + SHARD;
pub(super) const MAX_VIDEO: usize = 4 * 1024 * 1024;
const WINDOW: u64 = 5;
// Start the reordering grace period only after the sender has moved on.
// In particular a large initial key frame may still be pacing out.
const GRACE: Duration = Duration::from_millis(50);

fn header(kind: u8, seq: u64, size: usize) -> BytesMut {
    let mut p = BytesMut::with_capacity(size);
    p.put_u8(kind);
    p.put_u64(seq);
    p
}

pub(super) fn watermark(seq: u64) -> Bytes {
    header(WATERMARK, seq, 9).freeze()
}

pub(super) fn is_watermark(p: &[u8]) -> bool {
    p.first() == Some(&WATERMARK)
}

pub(super) fn audio(seq: u64, body: &[u8]) -> Result<Bytes> {
    ensure!(!body.is_empty() && body.len() + 9 <= DATAGRAM, "audio size");
    let mut p = header(AUDIO, seq, body.len() + 9);
    p.put_slice(body);
    Ok(p.freeze())
}

fn xor(dst: &mut [u8], src: &[u8]) {
    for (x, y) in dst.iter_mut().zip(src) {
        *x ^= y;
    }
}

// The index is the data shard number or, for parity, the group number.
// The last shard of each frame is implicitly zero padded for XOR.
pub(super) fn video(seq: u64, body: &[u8]) -> impl Iterator<Item = Bytes> + '_ {
    body.chunks(GROUP * SHARD)
        .enumerate()
        .flat_map(move |(group, chunk)| {
            let n = chunk.len().div_ceil(SHARD);
            let mut parity = [0u8; SHARD];
            (0..=n).map(move |i| {
                let (kind, index, payload) = if i == n {
                    (XOR, group, &parity[..SHARD.min(chunk.len())])
                } else {
                    let data = &chunk[i * SHARD..chunk.len().min((i + 1) * SHARD)];
                    xor(&mut parity, data);
                    (DATA, group * GROUP + i, data)
                };
                let mut p = header(kind, seq, HEADER + payload.len());
                p.put_u32(body.len() as u32);
                p.put_u16(index as u16);
                p.put_slice(payload);
                p.freeze()
            })
        })
}

struct Assembly {
    body: Vec<u8>,
    seen: Vec<bool>,
    parity: Vec<Option<Bytes>>,
    remaining: usize,
}

impl Assembly {
    fn new(size: usize) -> Self {
        let n = size.div_ceil(SHARD);
        Self {
            body: vec![0; size],
            seen: vec![false; n],
            parity: vec![None; n.div_ceil(GROUP)],
            remaining: n,
        }
    }

    fn add(&mut self, kind: u8, index: usize, data: Bytes) -> Result<()> {
        let group = if kind == XOR {
            ensure!(index < self.parity.len(), "parity index");
            ensure!(
                data.len() == SHARD.min(self.body.len() - index * GROUP * SHARD),
                "parity size"
            );
            self.parity[index] = Some(data);
            index
        } else {
            ensure!(index < self.seen.len(), "shard index");
            let offset = index * SHARD;
            ensure!(
                data.len() == SHARD.min(self.body.len() - offset),
                "shard size"
            );
            if self.seen[index] {
                return Ok(());
            }
            self.body[offset..offset + data.len()].copy_from_slice(&data);
            self.seen[index] = true;
            self.remaining -= 1;
            index / GROUP
        };

        if let Some(check) = &self.parity[group] {
            let start = group * GROUP;
            let end = self.seen.len().min(start + GROUP);
            let mut missing = (start..end).filter(|&i| !self.seen[i]);
            if let (Some(lost), None) = (missing.next(), missing.next()) {
                let mut recovered = [0u8; SHARD];
                recovered[..check.len()].copy_from_slice(check);
                for i in start..end {
                    if i != lost {
                        xor(
                            &mut recovered,
                            &self.body[i * SHARD..self.body.len().min((i + 1) * SHARD)],
                        );
                    }
                }
                let offset = lost * SHARD;
                let len = SHARD.min(self.body.len() - offset);
                self.body[offset..offset + len].copy_from_slice(&recovered[..len]);
                self.seen[lost] = true;
                self.remaining -= 1;
            }
        }
        Ok(())
    }
}

#[derive(Default)]
pub(super) struct Receiver {
    video: u64,
    audio: u64,
    sent: u64,
    gap: Option<Instant>,
    pending: BTreeMap<u64, Assembly>,
}

impl Receiver {
    pub(super) fn deadline(&self) -> Option<Instant> {
        self.gap.map(|t| t + GRACE)
    }

    pub(super) fn push(&mut self, mut p: Bytes, now: Instant) -> Result<Option<Message>> {
        ensure!((9..=DATAGRAM).contains(&p.len()), "datagram size");
        let kind = p.get_u8();
        let seq = p.get_u64();
        if kind == AUDIO {
            if seq <= self.audio {
                return Ok(None);
            }
            ensure!(!p.is_empty(), "empty audio");
            let mut msg = Message::new();
            msg.set_audio_frame(AudioFrame::parse_from_bytes(&p)?);
            self.audio = seq;
            return Ok(Some(msg));
        }
        if seq <= self.video {
            return Ok(None);
        }
        ensure!(
            seq - self.video <= WINDOW,
            "LAN video reorder window exceeded"
        );
        if kind == WATERMARK {
            ensure!(p.is_empty(), "watermark size");
            self.sent = self.sent.max(seq);
        } else {
            ensure!(
                matches!(kind, DATA | XOR) && p.len() > HEADER - 9,
                "shard header"
            );
            let size = p.get_u32() as usize;
            let index = p.get_u16() as usize;
            ensure!((1..=MAX_VIDEO).contains(&size), "video size");
            let frame = self
                .pending
                .entry(seq)
                .or_insert_with(|| Assembly::new(size));
            ensure!(frame.body.len() == size, "inconsistent video size");
            frame.add(kind, index, p)?;
            let last = kind == XOR && index + 1 == frame.parity.len();
            self.sent = self.sent.max(if last { seq } else { seq - 1 });
        }
        self.pop(now)
    }

    pub(super) fn pop(&mut self, now: Instant) -> Result<Option<Message>> {
        if self.sent > self.video {
            self.gap.get_or_insert(now);
        }
        if !self
            .pending
            .first_key_value()
            .is_some_and(|(&seq, f)| seq == self.video + 1 && f.remaining == 0)
        {
            return Ok(None);
        }
        let Some((seq, frame)) = self.pending.pop_first() else {
            return Ok(None);
        };
        let mut msg = Message::new();
        let vf = VideoFrame::parse_from_tokio_bytes(&Bytes::from(frame.body))?;
        ensure!(vf.union.is_some(), "empty video");
        msg.set_video_frame(vf);
        self.video = seq;
        self.gap = (self.sent > seq).then_some(now);
        Ok(Some(msg))
    }
}
