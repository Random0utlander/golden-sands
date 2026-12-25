use serde::Deserialize;
use std::sync::OnceLock;

#[derive(Deserialize)]
#[serde(default)]
pub struct Settings {
    pub particles: u32,
    pub fps: f64,
    pub wallpaper: bool,
    pub interactive: bool,
    pub low_power: bool,
    pub scene_seconds: f32,
    pub pull: f32,
    pub brightness: f32,
    pub colour: [f32; 3],
    pub scenes: Vec<String>,
    pub audio: bool,
    pub audio_strength: f32,
    pub audio_device: String,
}

impl Default for Settings {
    fn default() -> Self {
        Self {
            particles: 300_000,
            fps: 30.0,
            wallpaper: true,
            interactive: false,
            low_power: false,
            scene_seconds: 20.0,
            pull: 0.65,
            brightness: 1.4,
            colour: [1.0; 3],
            scenes: ["drift", "vortex", "drift", "twin"].map(String::from).to_vec(),
            audio: true,
            audio_strength: 1.0,
            audio_device: String::new(),
        }
    }
}

pub fn get() -> &'static Settings {
    static SETTINGS: OnceLock<Settings> = OnceLock::new();
    SETTINGS.get_or_init(load)
}

fn load() -> Settings {
    // Next to the exe first (for frame-rust), then the current folder.
    let beside_exe = std::env::current_exe()
        .ok()
        .map(|p| p.with_file_name("settings.toml"));
    let text = beside_exe
        .and_then(|p| std::fs::read_to_string(p).ok())
        .or_else(|| std::fs::read_to_string("settings.toml").ok());

    let mut s: Settings = match text {
        Some(t) => toml::from_str(&t).unwrap_or_else(|e| {
            eprintln!("settings.toml ignored: {e}");
            Settings::default()
        }),
        None => Settings::default(),
    };

    s.particles = s.particles.clamp(1_000, 1_000_000);
    s.fps = s.fps.clamp(10.0, 240.0);
    s.scene_seconds = s.scene_seconds.max(1.0);
    if s.scenes.is_empty() {
        s.scenes.push("drift".into());
    }
    s
}