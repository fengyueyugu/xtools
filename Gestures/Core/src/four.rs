// The raw stream is a snapshot. A missing path in one sample is not proof that
// an entire finger stroke ended. Keep a four-slot spatial footprint for each strike.
use super::{Contact, Frame, Gesture};

const STAGGER: f64 = 0.120;
const MAX_DURATION: f64 = 0.320;
const PATH_DROPOUT: f64 = 0.038;
const DEBOUNCE: f64 = 0.032;
const DRIFT: f64 = 0.05;
const REACQUIRE: f64 = 0.035;

#[repr(u32)]
#[derive(Clone, Copy, Default, Eq, PartialEq)]
pub(super) enum Progress {
    #[default]
    Idle,
    Landing,
    FourDown,
    Waiting,
    SecondLanding,
    SecondDown,
    Complete,
    Moved,
    ExtraFinger,
    Staggered,
    LongHold,
    Incomplete,
    BrokenStream,
    Expired,
}

#[derive(Clone, Copy, Default)]
struct Slot {
    id: u32,
    x: f64,
    y: f64,
    last_seen: f64,
    missing: bool,
}
impl Slot {
    fn distance(&self, p: &Contact) -> f64 {
        (self.x - p.x).powi(2) + (self.y - p.y).powi(2)
    }
}

#[derive(Default)]
struct Strike {
    start: f64,
    slots: [Slot; 4],
    count: usize,
    peak: usize,
    problem: Option<Progress>,
}

impl Strike {
    fn sample(&mut self, frame: &Frame<'_>) -> Result<(), Progress> {
        if frame.down_count > 4 {
            return Err(Progress::ExtraFinger);
        }
        if frame.timestamp - self.start > MAX_DURATION {
            return Err(Progress::LongHold);
        }
        let mut used = [false; 4];
        // Match existing path IDs first so sample ordering cannot steal another slot.
        for p in frame.down_contacts() {
            if let Some(i) = self.slots[..self.count].iter().position(|s| s.id == p.id) {
                let s = &mut self.slots[i];
                if s.distance(p) > DRIFT * DRIFT {
                    return Err(Progress::Moved);
                }
                if s.missing && frame.timestamp - s.last_seen > PATH_DROPOUT {
                    return Err(Progress::BrokenStream);
                }
                s.last_seen = frame.timestamp;
                s.missing = false;
                used[i] = true;
            }
        }
        for p in frame.down_contacts() {
            if self.slots[..self.count].iter().any(|s| s.id == p.id) {
                continue;
            }
            // A controller may assign a fresh path after a one-frame dropout.
            let previous = (0..self.count)
                .filter(|&i| {
                    let s = &self.slots[i];
                    !used[i]
                        && frame.timestamp - s.last_seen <= PATH_DROPOUT
                        && s.distance(p) <= REACQUIRE * REACQUIRE
                })
                .min_by(|&a, &b| {
                    self.slots[a]
                        .distance(p)
                        .total_cmp(&self.slots[b].distance(p))
                });
            if let Some(i) = previous {
                self.slots[i].id = p.id;
                self.slots[i].last_seen = frame.timestamp;
                self.slots[i].missing = false;
                used[i] = true;
            } else {
                if self.count == 4 {
                    return Err(Progress::ExtraFinger);
                }
                if frame.timestamp - self.start > STAGGER {
                    return Err(Progress::Staggered);
                }
                self.slots[self.count] = Slot {
                    id: p.id,
                    x: p.x,
                    y: p.y,
                    last_seen: frame.timestamp,
                    missing: false,
                };
                used[self.count] = true;
                self.count += 1;
            }
        }
        for (slot, seen) in self.slots[..self.count].iter_mut().zip(used) {
            slot.missing = !seen;
        }
        Ok(())
    }

    fn center(&self) -> (f64, f64) {
        let fingers = &self.slots[..self.count];
        let n = self.count as f64;
        (
            fingers.iter().map(|s| s.x).sum::<f64>() / n,
            fingers.iter().map(|s| s.y).sum::<f64>() / n,
        )
    }
}

#[derive(Clone, Copy)]
struct Tap {
    up: f64,
    center: (f64, f64),
    slots: [Slot; 4],
}
impl Tap {
    fn near(&self, strike: &Strike) -> bool {
        let (x, y) = strike.center();
        (x - self.center.0).powi(2) + (y - self.center.1).powi(2) <= 0.16_f64.powi(2)
    }

    fn is_tail(&self, strike: &Strike, up: f64) -> bool {
        strike.problem.is_none()
            && strike.count <= 2
            && up - strike.start <= DEBOUNCE
            && strike.start - self.up <= 0.080
            && strike.slots[..strike.count].iter().all(|s| {
                self.slots
                    .iter()
                    .any(|f| (f.x - s.x).powi(2) + (f.y - s.y).powi(2) <= DRIFT * DRIFT)
            })
    }
}

pub(super) struct FourDoubleTap {
    strike: Option<Strike>,
    first: Option<Tap>,
    last_good: Option<Tap>,
    pub(super) progress: Progress,
    pub(super) interval: f64,
}
impl Default for FourDoubleTap {
    fn default() -> Self {
        Self {
            strike: None,
            first: None,
            last_good: None,
            progress: Progress::Idle,
            interval: 0.5,
        }
    }
}
impl FourDoubleTap {
    pub(super) fn observe(&mut self, frame: &Frame<'_>) -> Gesture {
        if self.strike.is_none()
            && self
                .first
                .is_some_and(|first| frame.timestamp - first.up > self.interval)
        {
            self.first = None;
            self.progress = Progress::Expired;
        }
        if frame.down_count != 0 {
            let strike = self.strike.get_or_insert_with(|| Strike {
                start: frame.timestamp,
                ..Default::default()
            });
            strike.peak = strike.peak.max(frame.down_count);
            if strike.problem.is_none() {
                strike.problem = strike.sample(frame).err();
            }
            if strike.peak >= 3 || self.first.is_some() {
                self.progress = match strike.problem {
                    Some(reason) => reason,
                    None => match (self.first.is_some(), strike.peak == 4) {
                        (false, false) => Progress::Landing,
                        (false, true) => Progress::FourDown,
                        (true, false) => Progress::SecondLanding,
                        (true, true) => Progress::SecondDown,
                    },
                };
            }
            return Gesture::None;
        }

        let Some(strike) = self.strike.take() else {
            return Gesture::None;
        };
        let duration = frame.timestamp - strike.start;
        if self
            .first
            .is_some_and(|first| first.is_tail(&strike, frame.timestamp))
        {
            self.progress = Progress::Waiting;
            return Gesture::None;
        }
        let problem = strike.problem.or({
            if duration > MAX_DURATION {
                Some(Progress::LongHold)
            } else if strike.peak != 4 || duration < 0.012 {
                Some(Progress::Incomplete)
            } else {
                None
            }
        });
        if let Some(reason) = problem {
            if strike.peak >= 3 || self.first.is_some() {
                self.progress = reason;
            }
            self.first = None;
            return Gesture::None;
        }
        let this = Tap {
            up: frame.timestamp,
            center: strike.center(),
            slots: strike.slots,
        };
        if self
            .last_good
            .is_some_and(|tap| strike.start - tap.up < DEBOUNCE && tap.near(&strike))
        {
            self.last_good = Some(this);
            if let Some(first) = self.first.as_mut() {
                first.up = frame.timestamp;
                self.progress = Progress::Waiting;
            } else {
                self.progress = Progress::Complete;
            }
            return Gesture::None;
        }
        self.last_good = Some(this);
        if self
            .first
            .take()
            .is_some_and(|tap| tap.near(&strike) && strike.start - tap.up <= self.interval)
        {
            self.progress = Progress::Complete;
            Gesture::FourDoubleTap
        } else {
            self.first = Some(this);
            self.progress = Progress::Waiting;
            Gesture::FirstFourTap
        }
    }
}
