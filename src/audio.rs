use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use std::sync::atomic::{AtomicU32, Ordering::Relaxed};
use std::sync::Arc;

pub struct Audio {
    _stream: cpal::Stream, // dropping it stops capture
    raw: Arc<[AtomicU32; 3]>,
    peak: [f32; 3],
    smooth: [f32; 3],
    timer: f32,
    energy: f32,
}

impl Audio {
    pub fn new() -> Option<Self> {
        // On Windows, an input stream on an output device captures what it plays.
        let host = cpal::default_host();
        let wanted = crate::settings::get().audio_device.to_lowercase();

        let mut chosen = None;
        if !wanted.is_empty() {
            for device in host.output_devices().ok()? {
                let name = device.name().unwrap_or_default();
                println!("Found output: {name}");
                if chosen.is_none() && name.to_lowercase().contains(&wanted) {
                    chosen = Some(device);
                }
            }
            if chosen.is_none() {
                eprintln!("No output matches \"{wanted}\", using the default");
            }
        }
        let device = chosen.or_else(|| host.default_output_device())?;

        let config = device.default_output_config().ok()?;
        if config.sample_format() != cpal::SampleFormat::F32 {
            return None;
        }

        let channels = config.channels() as usize;
        let rate = config.sample_rate().0 as f32;
        let coeff = move |hz: f32| 1.0 - (-std::f32::consts::TAU * hz / rate).exp();
        let (low, mid, high) = (coeff(150.0), coeff(2000.0), coeff(4000.0));

        let raw: Arc<[AtomicU32; 3]> = Arc::default();
        let shared = raw.clone();
        let mut state = [0.0f32; 3];

        let stream = device
            .build_input_stream(
                &config.into(),
                move |data: &[f32], _: &cpal::InputCallbackInfo| {
                    let mut sum = [0.0f32; 3];
                    for frame in data.chunks(channels) {
                        let x = frame.iter().sum::<f32>() / channels as f32;
                        state[0] += low * (x - state[0]);
                        state[1] += mid * (x - state[1]);
                        state[2] += high * (x - state[2]);
                        let bands = [state[0], state[1] - state[0], x - state[2]];
                        for (s, b) in sum.iter_mut().zip(bands) {
                            *s += b * b;
                        }
                    }
                    let frames = (data.len() / channels).max(1) as f32;
                    for (out, s) in shared.iter().zip(sum) {
                        // For positive floats, the bit patterns sort like the values.
                        out.fetch_max((s / frames).sqrt().to_bits(), Relaxed);
                    }
                },
                |e| eprintln!("Audio error: {e}"),
                None,
            )
            .ok()?;
        stream.play().ok()?;

        Some(Self {
            _stream: stream,
            raw,
            peak: [0.02; 3],
            smooth: [0.0; 3],
            timer: 0.0,
            energy: 0.0,
        })
    }

    /// Returns [bass, mid, treble, overall], each about 0..1.
    pub fn bands(&mut self, dt: f32) -> [f32; 4] {
        for i in 0..3 {
            let value = f32::from_bits(self.raw[i].swap(0, Relaxed));
            // Auto gain, so quiet and loud music both work.
            self.peak[i] = value.max(self.peak[i] * (-0.2 * dt).exp()).max(0.02);
            let target = value / self.peak[i];
            // Quick to rise, slower to fall.
            // Bass, mids, highs. Lower numbers = smoother.
            let rise = [25.0, 2.0, 8.0];
            let fall = [5.0, 0.7, 3.0];
            let speed = if target > self.smooth[i] { rise[i] } else { fall[i] };
            self.smooth[i] += (target - self.smooth[i]) * (1.0 - (-speed * dt).exp());
        }
        self.timer += dt;
        let [b, m, t] = self.smooth;
        // Follows the song over a couple of seconds, never a single beat.
        let level = (b + m + t) / 3.0;
        self.energy += (level - self.energy) * (1.0 - (-0.6 * dt).exp());
        [b, m, t, self.energy]
    }
}