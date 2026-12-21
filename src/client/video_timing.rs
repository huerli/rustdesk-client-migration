//! Per-display samples. Only local monotonic durations cross the wire. The
//! counters are drained by the existing quality timer, with no frame history.
use std::time::{Duration, Instant};

// The receiver sees a gap before the decoder drains its backlog. Only a
// keyframe received *after* the gap can restore the dependency chain.
#[derive(Default)]
pub enum FrameGate {
    #[default]
    Ready,
    Waiting,
    ResumeAt(Instant),
}

impl FrameGate {
    pub fn invalidate(&mut self) -> bool {
        let request = !matches!(self, Self::Waiting);
        *self = Self::Waiting;
        request
    }

    // Only the first key after a gap starts a new dependency chain.
    pub fn key_received(&mut self, received: Instant) -> bool {
        if matches!(self, Self::Waiting) {
            *self = Self::ResumeAt(received);
            return true;
        }
        false
    }

    pub fn accepts(&self, received: Instant) -> bool {
        match self {
            Self::Ready => true,
            Self::Waiting => false,
            Self::ResumeAt(key) => received >= *key,
        }
    }
}

#[derive(Default)]
struct Mean {
    sum: u64,
    count: u64,
}

impl Mean {
    fn add(&mut self, micros: u32) {
        self.sum += u64::from(micros);
        self.count += 1;
    }

    fn sample(&self) -> Option<u32> {
        self.sum.checked_div(self.count).map(|us| us as u32)
    }
}

fn micros(d: Duration) -> u32 {
    d.as_micros().min(u32::MAX as u128) as u32
}

#[derive(Default)]
pub struct FrameCounters {
    capture: Mean,
    encode: Mean,
    queue: Mean,
    decode: Mean,
    submit: Mean,
    skipped: u32,
    texture: bool,
}

#[derive(Debug, serde::Serialize)]
pub struct VideoTiming {
    capture_us: Option<u32>,
    encode_us: Option<u32>,
    queue_us: Option<u32>,
    decode_us: Option<u32>,
    submit_us: Option<u32>,
    skipped: u32,
    texture: bool,
}

impl FrameCounters {
    pub fn record(
        &mut self,
        capture_us: u32,
        encode_us: u32,
        queued: Duration,
        decoded: Duration,
        submitted: Option<Duration>,
        texture: bool,
    ) {
        // A peer can omit either duration independently. Never average a
        // missing value into the samples from a fresh desktop capture.
        if capture_us != 0 {
            self.capture.add(capture_us);
        }
        if encode_us != 0 {
            self.encode.add(encode_us);
        }
        self.queue.add(micros(queued));
        self.decode.add(micros(decoded));
        if let Some(submitted) = submitted {
            self.submit.add(micros(submitted));
        } else {
            self.skipped += 1;
        }
        self.texture = texture;
    }

    pub fn snapshot(self, elapsed_ms: u128) -> (i32, Option<VideoTiming>) {
        let fps = (u128::from(self.submit.count) * 1000 / elapsed_ms.max(1)) as i32;
        let sample = (self.decode.count != 0).then(|| VideoTiming {
            capture_us: self.capture.sample(),
            encode_us: self.encode.sample(),
            queue_us: self.queue.sample(),
            decode_us: self.decode.sample(),
            submit_us: self.submit.sample(),
            skipped: self.skipped,
            texture: self.texture,
        });
        (fps, sample)
    }
}

// Preserve every compressed dependency and recording sample. Only skip the
// display callback of a decoded, stale frame. Never hold the last picture,
// and keep making visible progress even under sustained decoder pressure.
pub fn can_skip_submit(queued: Duration, newer: usize, since_submit: Duration) -> bool {
    newer > 0
        && (newer > 1 || queued >= Duration::from_micros(8_333))
        && since_submit < Duration::from_millis(33)
}
