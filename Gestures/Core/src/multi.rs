use super::{Contact, Frame, Gesture};

#[derive(Default)]
pub(super) struct MultiFinger {
    pub(super) mask: u32,
    stroke: Option<Stroke>,
}

impl MultiFinger {
    pub(super) fn observe(&mut self, frame: &Frame<'_>, primary: Gesture) -> Gesture {
        if self.mask == 0 {
            return Gesture::None;
        }
        if frame.down_count == 0 {
            let Some(mut stroke) = self.stroke.take() else {
                return Gesture::None;
            };
            stroke.sample(frame);
            let found = stroke.finish(frame.timestamp);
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
                Some(p) if p.down == 1 && !path.ended => path.update(p),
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
        if (0.012..=0.230).contains(&(time - self.start))
            && paths.iter().all(|p| p.max_distance_sq <= 0.035_f64.powi(2))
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
