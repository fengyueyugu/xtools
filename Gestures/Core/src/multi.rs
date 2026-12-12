use super::{Contact, Frame, Gesture};

#[derive(Default)]
pub(super) struct MultiFinger {
    pub(super) mask: u32,
    stroke: Option<Stroke>,
    previous: Option<(Gesture, f64, f64, f64)>,
}

impl MultiFinger {
    pub(super) fn observe(
        &mut self,
        frame: &Frame<'_>,
        primary: Gesture,
        interval: f64,
    ) -> Gesture {
        if self.mask == 0 {
            return Gesture::None;
        }
        if frame.down_count == 0 {
            let Some(mut stroke) = self.stroke.take() else {
                return Gesture::None;
            };
            stroke.sample(frame);
            let found = stroke.finish(frame.timestamp);
            let previous = self.previous.take();
            let pair = match found {
                Gesture::TwoTap => Gesture::TwoDoubleTap,
                Gesture::ThreeTap => Gesture::ThreeDoubleTap,
                Gesture::FiveTap => Gesture::FiveDoubleTap,
                _ => Gesture::None,
            };
            if pair != Gesture::None && self.mask & (1 << pair as u32) != 0 {
                let points = &stroke.paths[..stroke.count];
                let x = points.iter().map(|p| p.x).sum::<f64>() / stroke.count as f64;
                let y = points.iter().map(|p| p.y).sum::<f64>() / stroke.count as f64;
                if let Some((_, up, _, _)) = previous.filter(|(last, _, px, py)| {
                    *last == found && (x - px).powi(2) + (y - py).powi(2) <= 0.14_f64.powi(2)
                }) {
                    // A momentary loss of every contact is not a second tap.
                    if stroke.start - up < 0.032 {
                        self.previous = previous;
                        return Gesture::None;
                    }
                    if frame.timestamp - up <= interval {
                        return pair;
                    }
                }
                // Swift resolves the single only after the double-tap deadline
                // when a double is actually assigned in the foreground app.
                self.previous = Some((found, frame.timestamp, x, y));
                return found;
            }
            return if self.mask & (1 << found as u32) != 0 {
                found
            } else {
                Gesture::None
            };
        }
        let stroke = self.stroke.get_or_insert_with(|| Stroke {
            start: frame.timestamp,
            ..Stroke::default()
        });
        if primary != Gesture::None {
            self.previous = None;
            stroke.rejected = true;
        }
        stroke.sample(frame);
        Gesture::None
    }
}

#[derive(Default, Clone, Copy)]
struct Path {
    id: u32,
    x: f64,
    y: f64,
    dx: f64,
    dy: f64,
    max_distance_sq: f64,
    ended: bool,
    last_seen: f64,
}

impl Path {
    fn update(&mut self, p: &Contact) {
        self.dx = p.x - self.x;
        self.dy = p.y - self.y;
        self.max_distance_sq = self
            .max_distance_sq
            .max(self.dx * self.dx + self.dy * self.dy);
    }
}

#[derive(Default)]
struct Stroke {
    start: f64,
    paths: [Path; 5],
    count: usize,
    peak: usize,
    rejected: bool,
}

impl Stroke {
    fn sample(&mut self, frame: &Frame<'_>) {
        if self.rejected {
            return;
        }
        if frame.down_count > 5 || frame.timestamp - self.start > 1.2 {
            self.rejected = true;
            return;
        }
        self.peak = self.peak.max(frame.down_count);
        for path in &mut self.paths[..self.count] {
            match frame.sample(path.id) {
                Some(p)
                    if p.down == 1
                        && (!path.ended
                            || (frame.timestamp - path.last_seen <= 0.038
                                && (p.x - path.x - path.dx).powi(2)
                                    + (p.y - path.y - path.dy).powi(2)
                                    <= 0.035_f64.powi(2))) =>
                {
                    path.ended = false;
                    path.last_seen = frame.timestamp;
                    path.update(p);
                }
                Some(p) if p.down == 1 => {
                    self.rejected = true;
                    return;
                }
                _ => path.ended = true,
            }
        }
        for contact in frame.down_contacts() {
            if self.paths[..self.count].iter().any(|p| p.id == contact.id) {
                continue;
            }
            // Some controllers replace a path ID on a single missed sample.
            // Only reconnect a nearby finger that is actually absent.
            if let Some(path) = self.paths[..self.count].iter_mut().find(|p| {
                p.ended
                    && frame.timestamp - p.last_seen <= 0.038
                    && (contact.x - p.x - p.dx).powi(2) + (contact.y - p.y - p.dy).powi(2)
                        <= 0.035_f64.powi(2)
            }) {
                path.id = contact.id;
                path.ended = false;
                path.last_seen = frame.timestamp;
                path.update(contact);
                continue;
            }
            if self.count == 5
                || frame.timestamp - self.start > 0.110
                || self.paths[..self.count].iter().any(|p| p.ended)
            {
                self.rejected = true;
                return;
            }
            self.paths[self.count] = Path {
                id: contact.id,
                x: contact.x,
                y: contact.y,
                last_seen: frame.timestamp,
                ..Path::default()
            };
            self.count += 1;
        }
    }

    fn finish(&self, time: f64) -> Gesture {
        if self.rejected || self.count != self.peak || self.count < 2 {
            return Gesture::None;
        }
        let paths = &self.paths[..self.count];
        if (0.012..=0.270).contains(&(time - self.start))
            && paths.iter().all(|p| p.max_distance_sq <= 0.040_f64.powi(2))
        {
            return match self.count {
                2 => Gesture::TwoTap,
                3 => Gesture::ThreeTap,
                5 => Gesture::FiveTap,
                _ => Gesture::None,
            };
        }
        // Each finger must travel along the same axis. A pinch or a rotating
        // contact cluster can move its center by just as much as a short swipe.
        let first = &paths[0];
        let horizontal = first.dx.abs() >= first.dy.abs();
        let sign = if horizontal {
            first.dx.signum()
        } else {
            first.dy.signum()
        };
        if !paths.iter().all(|p| {
            let (travel, cross) = if horizontal {
                (p.dx, p.dy)
            } else {
                (p.dy, p.dx)
            };
            travel * sign >= 0.115 && cross.abs() <= travel.abs() * 0.65
        }) {
            return Gesture::None;
        }
        let options = match self.count {
            2 => [
                Gesture::TwoLeft,
                Gesture::TwoRight,
                Gesture::TwoUp,
                Gesture::TwoDown,
            ],
            3 => [
                Gesture::ThreeLeft,
                Gesture::ThreeRight,
                Gesture::ThreeUp,
                Gesture::ThreeDown,
            ],
            4 => [
                Gesture::FourLeft,
                Gesture::FourRight,
                Gesture::FourUp,
                Gesture::FourDown,
            ],
            5 => [
                Gesture::FiveLeft,
                Gesture::FiveRight,
                Gesture::FiveUp,
                Gesture::FiveDown,
            ],
            _ => return Gesture::None,
        };
        match (horizontal, sign > 0.0) {
            (true, false) => options[0],
            (true, true) => options[1],
            (false, true) => options[2],
            (false, false) => options[3],
        }
    }
}
