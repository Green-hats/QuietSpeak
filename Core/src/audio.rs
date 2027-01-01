use anyhow::{anyhow, Context, Result};
use audiopus::coder::Encoder;
use cpal::{
    traits::{DeviceTrait, HostTrait, StreamTrait},
    Device, DeviceId, SampleFormat, Stream,
};
use serde_json::{json, Value};
use std::{
    collections::HashMap,
    sync::{
        atomic::{AtomicBool, AtomicU32, AtomicU8, Ordering},
        Arc, Mutex,
    },
};
use tokio::sync::mpsc;
use tsclientlib::{
    audio::{AudioHandler, Error as QueueError},
    ClientId,
};
use tsproto_packets::packets::{AudioData, CodecType, Direction, InAudioBuf, OutAudio, OutPacket};

pub const FRAME: usize = 960;
const RNNOISE_FRAME: usize = nnnoiseless::DenoiseState::FRAME_SIZE;
const PCM16_SCALE: f32 = 32_768.0;
const SAMPLE_RATE: f32 = 48_000.0;
const TEST_TONE_SAMPLES: usize = 48_000 * 4 / 5;
const VAD_HOLD_FRAMES: u16 = 14; // 14 * 20 ms = 280 ms speech tail hold
const VAD_HYSTERESIS: f32 = 0.04;

pub fn sanitize_volume(volume: f32) -> f32 {
    if volume.is_finite() {
        volume.clamp(0.0, 1.5)
    } else {
        1.0
    }
}

pub fn sanitize_client_volume(volume: f32) -> f32 {
    if volume.is_finite() {
        volume.clamp(0.0, 2.0)
    } else {
        1.0
    }
}

pub fn sanitize_vad_threshold(threshold: f32) -> f32 {
    if threshold.is_finite() {
        threshold.clamp(0.05, 0.95)
    } else {
        0.35
    }
}

/// Maps a mono PCM frame to a perceptually balanced 0.0..=1.0 meter value (-60 dBFS..0 dBFS).
pub fn rms_to_level(frame: &[f32]) -> f32 {
    if frame.is_empty() {
        return 0.0;
    }
    let mean_sq = frame.iter().map(|s| s * s).sum::<f32>() / frame.len() as f32;
    let rms = mean_sq.sqrt();
    if !rms.is_finite() || rms <= 1e-6 {
        return 0.0;
    }
    let db = 20.0 * rms.log10();
    ((db + 60.0) / 60.0).clamp(0.0, 1.0)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SoundCue {
    TestOutput,
    PttOn,
    PttOff,
    ChannelJoin,
    ChannelLeave,
    DeafenOn,
    DeafenOff,
    Connected,
    Disconnected,
    Poke,
}

impl SoundCue {
    pub fn from_name(name: &str) -> Option<Self> {
        match name {
            "testOutput" => Some(Self::TestOutput),
            "pttOn" => Some(Self::PttOn),
            "pttOff" => Some(Self::PttOff),
            "channelJoin" => Some(Self::ChannelJoin),
            "channelLeave" => Some(Self::ChannelLeave),
            "deafenOn" => Some(Self::DeafenOn),
            "deafenOff" => Some(Self::DeafenOff),
            "connected" => Some(Self::Connected),
            "disconnected" => Some(Self::Disconnected),
            "poke" => Some(Self::Poke),
            _ => None,
        }
    }

    pub fn synthesize(self) -> Vec<f32> {
        match self {
            Self::TestOutput => render_glide(660.0, 660.0, TEST_TONE_SAMPLES, 0.12, 1440),
            Self::PttOn => render_glide(520.0, 680.0, ms_samples(52), 0.075, ms_samples(10)),
            Self::PttOff => render_glide(540.0, 410.0, ms_samples(48), 0.065, ms_samples(10)),
            Self::ChannelJoin => concat_cues(&[
                render_glide(587.33, 587.33, ms_samples(55), 0.07, ms_samples(12)),
                vec![0.0; ms_samples(18)],
                render_glide(880.0, 880.0, ms_samples(85), 0.07, ms_samples(16)),
            ]),
            Self::ChannelLeave => concat_cues(&[
                render_glide(659.25, 659.25, ms_samples(55), 0.065, ms_samples(12)),
                vec![0.0; ms_samples(18)],
                render_glide(493.88, 493.88, ms_samples(85), 0.065, ms_samples(16)),
            ]),
            Self::DeafenOn => render_glide(440.0, 330.0, ms_samples(78), 0.075, ms_samples(14)),
            Self::DeafenOff => render_glide(330.0, 440.0, ms_samples(78), 0.075, ms_samples(14)),
            Self::Connected => concat_cues(&[
                render_glide(523.25, 523.25, ms_samples(58), 0.07, ms_samples(12)),
                vec![0.0; ms_samples(16)],
                render_glide(783.99, 783.99, ms_samples(96), 0.075, ms_samples(18)),
            ]),
            Self::Disconnected => {
                render_glide(392.0, 311.13, ms_samples(108), 0.075, ms_samples(18))
            }
            Self::Poke => concat_cues(&[
                render_glide(783.99, 783.99, ms_samples(48), 0.08, ms_samples(10)),
                vec![0.0; ms_samples(24)],
                render_glide(1046.50, 1046.50, ms_samples(72), 0.08, ms_samples(14)),
            ]),
        }
    }
}

fn ms_samples(ms: usize) -> usize {
    (SAMPLE_RATE as usize * ms) / 1000
}

fn render_glide(
    start_hz: f32,
    end_hz: f32,
    length: usize,
    amplitude: f32,
    fade_samples: usize,
) -> Vec<f32> {
    if length == 0 {
        return Vec::new();
    }
    let fade = fade_samples.max(1) as f32;
    let mut out = Vec::with_capacity(length);
    let mut phase = 0.0f32;
    let denom = (length.saturating_sub(1)).max(1) as f32;
    for i in 0..length {
        let t = i as f32 / denom;
        let hz = start_hz + (end_hz - start_hz) * t;
        phase += hz * std::f32::consts::TAU / SAMPLE_RATE;
        let remaining = length - 1 - i;
        let env = ((i.min(remaining) as f32) / fade).min(1.0);
        // Smooth sine-squared fade avoids any click or buzz.
        let smooth_env = 0.5 - 0.5 * (env * std::f32::consts::PI).cos();
        out.push(phase.sin() * amplitude * smooth_env);
    }
    out
}

fn concat_cues(parts: &[Vec<f32>]) -> Vec<f32> {
    let total = parts.iter().map(Vec::len).sum();
    let mut out = Vec::with_capacity(total);
    for part in parts {
        out.extend_from_slice(part);
    }
    out
}

#[derive(Default)]
struct CueBuffer {
    samples: Vec<f32>,
    cursor: usize,
}

impl CueBuffer {
    fn play(&mut self, samples: Vec<f32>) {
        self.samples = samples;
        self.cursor = 0;
    }

    fn next_sample(&mut self) -> f32 {
        if self.cursor < self.samples.len() {
            let value = self.samples[self.cursor];
            self.cursor += 1;
            if self.cursor >= self.samples.len() {
                self.samples.clear();
                self.cursor = 0;
            }
            value
        } else {
            0.0
        }
    }

    #[cfg(test)]
    fn is_idle(&self) -> bool {
        self.cursor >= self.samples.len()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum VadDecision {
    SendFrame,
    EndOfSpeech,
    Silence,
}

#[derive(Debug, Default)]
struct VadGate {
    active: bool,
    hold_frames: u16,
}

impl VadGate {
    fn reset(&mut self) {
        self.active = false;
        self.hold_frames = 0;
    }

    fn is_active(&self) -> bool {
        self.active
    }

    fn evaluate(&mut self, level: f32, enabled: bool, threshold: f32) -> VadDecision {
        if !enabled {
            self.active = true;
            self.hold_frames = 0;
            return VadDecision::SendFrame;
        }
        let open_threshold = sanitize_vad_threshold(threshold);
        let close_threshold = (open_threshold - VAD_HYSTERESIS).max(0.02);
        if self.active {
            if level >= close_threshold {
                self.hold_frames = VAD_HOLD_FRAMES;
                VadDecision::SendFrame
            } else if self.hold_frames > 0 {
                self.hold_frames -= 1;
                VadDecision::SendFrame
            } else {
                self.active = false;
                VadDecision::EndOfSpeech
            }
        } else if level >= open_threshold {
            self.active = true;
            self.hold_frames = VAD_HOLD_FRAMES;
            VadDecision::SendFrame
        } else {
            VadDecision::Silence
        }
    }
}

fn normalize_device_id(value: Option<String>) -> Option<String> {
    value.and_then(|s| {
        let trimmed = s.trim();
        if trimmed.is_empty() {
            None
        } else {
            Some(trimmed.to_owned())
        }
    })
}

fn device_name(device: &Device, fallback: &str) -> String {
    device
        .description()
        .map(|d| d.name().to_owned())
        .unwrap_or_else(|_| fallback.to_owned())
}

fn device_id_string(device: &Device) -> Option<String> {
    device.id().ok().map(|id| id.to_string())
}

fn resolve_output_device(preferred: Option<&str>) -> Result<Device> {
    let host = cpal::default_host();
    if let Some(id_str) = preferred.filter(|s| !s.is_empty()) {
        if let Ok(id) = id_str.parse::<DeviceId>() {
            if let Some(device) = host.device_by_id(&id) {
                if device.default_output_config().is_ok() {
                    return Ok(device);
                }
            }
        }
    }
    host.default_output_device().context("没有可用的输出设备")
}

fn resolve_input_device(preferred: Option<&str>) -> Result<Device> {
    let host = cpal::default_host();
    if let Some(id_str) = preferred.filter(|s| !s.is_empty()) {
        if let Ok(id) = id_str.parse::<DeviceId>() {
            if let Some(device) = host.device_by_id(&id) {
                if device.default_input_config().is_ok() {
                    return Ok(device);
                }
            }
        }
    }
    host.default_input_device().context("没有可用的麦克风")
}

pub fn list_devices() -> Value {
    let host = cpal::default_host();
    let inputs: Vec<Value> = host
        .input_devices()
        .map(|iter| {
            iter.filter_map(|device| {
                let id = device_id_string(&device)?;
                let name = device_name(&device, "输入设备");
                Some(json!({"id": id, "name": name}))
            })
            .collect()
        })
        .unwrap_or_default();
    let outputs: Vec<Value> = host
        .output_devices()
        .map(|iter| {
            iter.filter_map(|device| {
                let id = device_id_string(&device)?;
                let name = device_name(&device, "输出设备");
                Some(json!({"id": id, "name": name}))
            })
            .collect()
        })
        .unwrap_or_default();
    let default_input = host
        .default_input_device()
        .map(|d| device_name(&d, "系统默认麦克风"))
        .unwrap_or_else(|| "无可用麦克风".into());
    let default_output = host
        .default_output_device()
        .map(|d| device_name(&d, "系统默认输出设备"))
        .unwrap_or_else(|| "无可用输出设备".into());
    json!({
        "type": "audioDevices",
        "inputs": inputs,
        "outputs": outputs,
        "defaultInput": default_input,
        "defaultOutput": default_output
    })
}

pub struct Audio {
    playback: Option<Stream>,
    capture: Option<Stream>,
    pub gate: Arc<AtomicBool>,
    pub transmit: Arc<AtomicBool>,
    pub volume: Arc<AtomicU32>,
    pub codec: Arc<AtomicU8>,
    pub vad_enabled: Arc<AtomicBool>,
    pub vad_threshold: Arc<AtomicU32>,
    pub vad_speaking: Arc<AtomicBool>,
    pub noise_suppression: Arc<AtomicBool>,
    pub input_level: Arc<AtomicU32>,
    cue: Arc<Mutex<CueBuffer>>,
    handler: Arc<Mutex<AudioHandler<ClientId>>>,
    client_volumes: HashMap<ClientId, f32>,
    sender: mpsc::Sender<OutPacket>,
    preferred_input: Option<String>,
    preferred_output: Option<String>,
    active_input_id: Option<String>,
    active_output_id: Option<String>,
    playback_needs_recovery: Arc<AtomicBool>,
    capture_needs_recovery: Arc<AtomicBool>,
}

impl Audio {
    pub fn new(
        sender: mpsc::Sender<OutPacket>,
        preferred_input: Option<String>,
        preferred_output: Option<String>,
    ) -> Self {
        Self {
            playback: None,
            capture: None,
            gate: Arc::new(AtomicBool::new(false)),
            transmit: Arc::new(AtomicBool::new(false)),
            volume: Arc::new(AtomicU32::new(1f32.to_bits())),
            codec: Arc::new(AtomicU8::new(0)),
            vad_enabled: Arc::new(AtomicBool::new(false)),
            vad_threshold: Arc::new(AtomicU32::new(0.35f32.to_bits())),
            vad_speaking: Arc::new(AtomicBool::new(false)),
            noise_suppression: Arc::new(AtomicBool::new(false)),
            input_level: Arc::new(AtomicU32::new(0f32.to_bits())),
            cue: Arc::new(Mutex::new(CueBuffer::default())),
            handler: Arc::new(Mutex::new(AudioHandler::new())),
            client_volumes: HashMap::new(),
            sender,
            preferred_input: normalize_device_id(preferred_input),
            preferred_output: normalize_device_id(preferred_output),
            active_input_id: None,
            active_output_id: None,
            playback_needs_recovery: Arc::new(AtomicBool::new(false)),
            capture_needs_recovery: Arc::new(AtomicBool::new(false)),
        }
    }

    pub fn set_vad(&self, enabled: bool, threshold: f32) {
        self.vad_enabled.store(enabled, Ordering::Relaxed);
        self.vad_threshold.store(
            sanitize_vad_threshold(threshold).to_bits(),
            Ordering::Relaxed,
        );
    }

    pub fn set_noise_suppression(&self, enabled: bool) {
        self.noise_suppression.store(enabled, Ordering::Relaxed);
    }

    pub fn current_input_level(&self) -> f32 {
        f32::from_bits(self.input_level.load(Ordering::Relaxed))
    }

    pub fn is_vad_speaking(&self) -> bool {
        self.vad_speaking.load(Ordering::Relaxed)
    }

    pub fn set_client_volume(&mut self, client: ClientId, volume: f32) {
        let vol = sanitize_client_volume(volume);
        if (vol - 1.0).abs() < f32::EPSILON {
            self.client_volumes.remove(&client);
        } else {
            self.client_volumes.insert(client, vol);
        }
        if let Ok(mut handler) = self.handler.lock() {
            if vol <= 0.0 {
                handler.get_mut_queues().remove(&client);
            } else if let Some(queue) = handler.get_mut_queues().get_mut(&client) {
                queue.volume = vol;
            }
        }
    }

    pub fn client_volume(&self, client: ClientId) -> f32 {
        self.client_volumes.get(&client).copied().unwrap_or(1.0)
    }

    pub fn set_devices(
        &mut self,
        input: Option<String>,
        output: Option<String>,
        capture_wanted: bool,
        transmit_wanted: bool,
    ) -> Result<()> {
        let next_input = normalize_device_id(input);
        let next_output = normalize_device_id(output);
        let output_changed = self.preferred_output != next_output;
        let input_changed = self.preferred_input != next_input;
        self.preferred_input = next_input;
        self.preferred_output = next_output;

        if output_changed && self.playback.is_some() {
            self.playback = None;
            self.active_output_id = None;
            self.start_playback()?;
        }
        if input_changed && (self.capture.is_some() || capture_wanted) {
            self.gate.store(false, Ordering::SeqCst);
            self.transmit.store(false, Ordering::SeqCst);
            self.capture = None;
            self.active_input_id = None;
            if capture_wanted {
                self.set_capture_mode(true, transmit_wanted)?;
            }
        }
        Ok(())
    }

    pub fn start_playback(&mut self) -> Result<()> {
        if self.playback.is_some() {
            return Ok(());
        }
        let device = resolve_output_device(self.preferred_output.as_deref())?;
        let config = device.default_output_config()?;
        let channels = config.channels() as usize;
        let rate = config.sample_rate();
        if channels == 0 || rate == 0 {
            return Err(anyhow!(
                "输出设备参数无效（声道={channels}，采样率={rate}）"
            ));
        }
        let handler = self.handler.clone();
        let volume = self.volume.clone();
        let mut render = Renderer::new(handler, volume, self.cue.clone(), channels, rate);
        let recovery_flag = self.playback_needs_recovery.clone();
        let err = move |e| {
            recovery_flag.store(true, Ordering::Relaxed);
            crate::emit(
                json!({"type":"audioError", "message": format!("输出设备已变更或出错，正在尝试自动恢复：{e}")}),
            );
        };
        let stream = match config.sample_format() {
            SampleFormat::F32 => device.build_output_stream(
                config.config(),
                move |data: &mut [f32], _| render.fill(data),
                err,
                None,
            )?,
            SampleFormat::F64 => device.build_output_stream(
                config.config(),
                move |data: &mut [f64], _| render.fill(data),
                err,
                None,
            )?,
            SampleFormat::I16 => device.build_output_stream(
                config.config(),
                move |data: &mut [i16], _| render.fill(data),
                err,
                None,
            )?,
            SampleFormat::I32 => device.build_output_stream(
                config.config(),
                move |data: &mut [i32], _| render.fill(data),
                err,
                None,
            )?,
            SampleFormat::I8 => device.build_output_stream(
                config.config(),
                move |data: &mut [i8], _| render.fill(data),
                err,
                None,
            )?,
            SampleFormat::U16 => device.build_output_stream(
                config.config(),
                move |data: &mut [u16], _| render.fill(data),
                err,
                None,
            )?,
            SampleFormat::U32 => device.build_output_stream(
                config.config(),
                move |data: &mut [u32], _| render.fill(data),
                err,
                None,
            )?,
            SampleFormat::U8 => device.build_output_stream(
                config.config(),
                move |data: &mut [u8], _| render.fill(data),
                err,
                None,
            )?,
            other => return Err(anyhow!("输出设备的音频格式暂不支持：{other:?}")),
        };
        stream.play()?;
        self.playback = Some(stream);
        self.playback_needs_recovery.store(false, Ordering::Relaxed);
        self.active_output_id = device_id_string(&device);
        let name = device_name(&device, "系统默认输出设备");
        crate::emit(json!({"type":"audioDevice", "name":name, "id":self.active_output_id}));
        Ok(())
    }

    pub fn play_cue(&mut self, cue: SoundCue, volume: Option<f32>) -> Result<()> {
        if let Some(vol) = volume {
            self.volume
                .store(sanitize_volume(vol).to_bits(), Ordering::Relaxed);
        }
        self.start_playback()?;
        if let Ok(mut buffer) = self.cue.lock() {
            buffer.play(cue.synthesize());
        }
        Ok(())
    }

    pub fn test_output(&mut self, volume: f32) -> Result<()> {
        self.play_cue(SoundCue::TestOutput, Some(volume))
    }

    pub fn is_capturing(&self) -> bool {
        self.capture.is_some() && self.gate.load(Ordering::SeqCst)
    }

    pub fn current_codec(&self) -> CodecType {
        if self.codec.load(Ordering::Relaxed) == 1 {
            CodecType::OpusMusic
        } else {
            CodecType::OpusVoice
        }
    }

    pub fn set_capture_mode(&mut self, enabled: bool, transmit: bool) -> Result<()> {
        if !enabled {
            self.gate.store(false, Ordering::SeqCst);
            self.transmit.store(false, Ordering::SeqCst);
            self.vad_speaking.store(false, Ordering::Relaxed);
            self.input_level.store(0f32.to_bits(), Ordering::Relaxed);
            self.capture = None;
            self.active_input_id = None;
            self.capture_needs_recovery.store(false, Ordering::Relaxed);
            return Ok(());
        }
        self.transmit.store(transmit, Ordering::SeqCst);
        if self.is_capturing() {
            return Ok(());
        }
        self.gate.store(false, Ordering::SeqCst);
        if self.capture.is_none() {
            let device = resolve_input_device(self.preferred_input.as_deref())?;
            let config = device.default_input_config()?;
            let mut encoder = Capture::new(
                CaptureShared {
                    sender: self.sender.clone(),
                    gate: self.gate.clone(),
                    transmit: self.transmit.clone(),
                    codec: self.codec.clone(),
                    vad_enabled: self.vad_enabled.clone(),
                    vad_threshold: self.vad_threshold.clone(),
                    vad_speaking: self.vad_speaking.clone(),
                    noise_suppression: self.noise_suppression.clone(),
                    input_level: self.input_level.clone(),
                },
                config.channels() as usize,
                config.sample_rate(),
            )?;
            let recovery_flag = self.capture_needs_recovery.clone();
            let err = move |e| {
                recovery_flag.store(true, Ordering::Relaxed);
                crate::emit(
                    json!({"type":"audioError", "message":format!("麦克风已变更或出错，正在尝试自动恢复：{e}")}),
                );
            };
            let stream = match config.sample_format() {
                SampleFormat::F32 => device.build_input_stream(
                    config.config(),
                    move |data: &[f32], _| encoder.read(data),
                    err,
                    None,
                )?,
                SampleFormat::F64 => device.build_input_stream(
                    config.config(),
                    move |data: &[f64], _| encoder.read(data),
                    err,
                    None,
                )?,
                SampleFormat::I16 => device.build_input_stream(
                    config.config(),
                    move |data: &[i16], _| encoder.read(data),
                    err,
                    None,
                )?,
                SampleFormat::I32 => device.build_input_stream(
                    config.config(),
                    move |data: &[i32], _| encoder.read(data),
                    err,
                    None,
                )?,
                SampleFormat::I8 => device.build_input_stream(
                    config.config(),
                    move |data: &[i8], _| encoder.read(data),
                    err,
                    None,
                )?,
                SampleFormat::U16 => device.build_input_stream(
                    config.config(),
                    move |data: &[u16], _| encoder.read(data),
                    err,
                    None,
                )?,
                SampleFormat::U32 => device.build_input_stream(
                    config.config(),
                    move |data: &[u32], _| encoder.read(data),
                    err,
                    None,
                )?,
                SampleFormat::U8 => device.build_input_stream(
                    config.config(),
                    move |data: &[u8], _| encoder.read(data),
                    err,
                    None,
                )?,
                other => return Err(anyhow!("麦克风的音频格式暂不支持：{other:?}")),
            };
            stream.play()?;
            self.capture = Some(stream);
            self.capture_needs_recovery.store(false, Ordering::Relaxed);
            self.active_input_id = device_id_string(&device);
        }
        self.gate.store(true, Ordering::SeqCst);
        Ok(())
    }

    /// Rebuilds audio streams automatically after CoreAudio hot-plug or default device switch.
    pub fn poll_recovery(
        &mut self,
        check_device_change: bool,
        capture_wanted: bool,
        transmit_wanted: bool,
    ) {
        let mut recovered = false;

        let output_switched = check_device_change
            && self.playback.is_some()
            && resolve_output_device(self.preferred_output.as_deref())
                .ok()
                .and_then(|d| device_id_string(&d))
                != self.active_output_id;

        if self.playback_needs_recovery.swap(false, Ordering::Relaxed) || output_switched {
            self.playback = None;
            self.active_output_id = None;
            if self.start_playback().is_ok() {
                recovered = true;
            }
        }

        let input_switched = check_device_change
            && capture_wanted
            && self.capture.is_some()
            && resolve_input_device(self.preferred_input.as_deref())
                .ok()
                .and_then(|d| device_id_string(&d))
                != self.active_input_id;

        if (self.capture_needs_recovery.swap(false, Ordering::Relaxed) || input_switched)
            && capture_wanted
        {
            self.gate.store(false, Ordering::SeqCst);
            self.capture = None;
            self.active_input_id = None;
            if self.set_capture_mode(true, transmit_wanted).is_ok() {
                recovered = true;
            }
        }

        if recovered {
            crate::emit(list_devices());
            crate::emit(json!({"type": "audioRecovered"}));
        }
    }

    pub fn reset(&self) {
        if let Ok(mut h) = self.handler.lock() {
            h.reset();
        }
    }

    pub fn receive(&self, client: ClientId, packet: InAudioBuf) -> Result<()> {
        let vol = self.client_volume(client);
        if vol <= 0.0 {
            return Ok(());
        }
        let mut handler = self.handler.lock().map_err(|_| anyhow!("音频队列不可用"))?;
        receive_packet(&mut handler, client, packet)?;
        if let Some(queue) = handler.get_mut_queues().get_mut(&client) {
            queue.volume = vol;
        }
        Ok(())
    }
}

fn receive_packet(
    handler: &mut AudioHandler<ClientId>,
    client: ClientId,
    packet: InAudioBuf,
) -> Result<()> {
    // Keep a copy only for queue resynchronization. Late/duplicate datagrams are
    // normal UDP behavior, not decoder failures. Never reset other speakers.
    let backup = packet.raw_data().to_vec();
    match handler.handle_packet(client, packet) {
        Ok(_) | Err(QueueError::Duplicate(_)) => Ok(()),
        Err(QueueError::TooLate { wanted, got }) => {
            if got.wrapping_sub(wanted) < 0x8000 {
                handler.get_mut_queues().remove(&client);
                handler.handle_packet(client, InAudioBuf::try_new(Direction::S2C, backup)?)?;
            }
            Ok(())
        }
        Err(QueueError::QueueFull) => {
            handler.get_mut_queues().remove(&client);
            handler.handle_packet(client, InAudioBuf::try_new(Direction::S2C, backup)?)?;
            Ok(())
        }
        Err(error) => Err(error.into()),
    }
}

pub fn play_cue_offline(cue: SoundCue, volume: f32, preferred_output: Option<String>) {
    let wait_ms = match cue {
        SoundCue::TestOutput => 1100,
        _ => 260,
    };
    std::thread::spawn(move || {
        let (sender, _receiver) = mpsc::channel(1);
        let mut audio = Audio::new(sender, None, preferred_output);
        if let Err(error) = audio.play_cue(cue, Some(volume)) {
            if cue == SoundCue::TestOutput {
                crate::emit(
                    json!({"type":"audioError", "message":format!("无法测试扬声器：{error:#}")}),
                );
            }
            return;
        }
        std::thread::sleep(std::time::Duration::from_millis(wait_ms));
    });
}

struct CaptureShared {
    sender: mpsc::Sender<OutPacket>,
    gate: Arc<AtomicBool>,
    transmit: Arc<AtomicBool>,
    codec: Arc<AtomicU8>,
    vad_enabled: Arc<AtomicBool>,
    vad_threshold: Arc<AtomicU32>,
    vad_speaking: Arc<AtomicBool>,
    noise_suppression: Arc<AtomicBool>,
    input_level: Arc<AtomicU32>,
}

struct NoiseSuppressor {
    state: Box<nnnoiseless::DenoiseState<'static>>,
    dirty: bool,
    in_buf: [f32; RNNOISE_FRAME],
    out_buf: [f32; RNNOISE_FRAME],
}

impl NoiseSuppressor {
    fn new() -> Self {
        Self {
            state: nnnoiseless::DenoiseState::new(),
            dirty: false,
            in_buf: [0.0; RNNOISE_FRAME],
            out_buf: [0.0; RNNOISE_FRAME],
        }
    }

    fn reset(&mut self) {
        if self.dirty {
            self.state = nnnoiseless::DenoiseState::new();
            self.dirty = false;
        }
    }

    fn process_in_place(&mut self, frame: &mut [f32]) {
        self.dirty = true;
        for chunk in frame.as_chunks_mut::<RNNOISE_FRAME>().0 {
            for (dst, src) in self.in_buf.iter_mut().zip(chunk.iter()) {
                *dst = (*src * PCM16_SCALE).clamp(-32_768.0, 32_767.0);
            }
            self.state.process_frame(&mut self.out_buf, &self.in_buf);
            for (dst, src) in chunk.iter_mut().zip(self.out_buf.iter()) {
                *dst = if src.is_finite() {
                    (*src / PCM16_SCALE).clamp(-1.0, 1.0)
                } else {
                    0.0
                };
            }
        }
    }
}

// Convert the device's native sample rate to Opus's 48 kHz, carrying phase across callbacks.
struct Capture {
    encoder: Encoder,
    shared: CaptureShared,
    denoiser: NoiseSuppressor,
    vad: VadGate,
    smoothed_level: f32,
    channels: usize,
    step: f64,
    phase: f64,
    previous: f32,
    frame: Vec<f32>,
    output: [u8; 1275],
}

impl Capture {
    fn new(shared: CaptureShared, channels: usize, rate: u32) -> Result<Self> {
        if channels == 0 || rate == 0 {
            return Err(anyhow!("麦克风参数无效（声道={channels}，采样率={rate}）"));
        }
        Ok(Self {
            encoder: Encoder::new(
                audiopus::SampleRate::Hz48000,
                audiopus::Channels::Mono,
                audiopus::Application::Voip,
            )?,
            shared,
            denoiser: NoiseSuppressor::new(),
            vad: VadGate::default(),
            smoothed_level: 0.0,
            channels,
            step: 48000.0 / rate as f64,
            phase: 0.0,
            previous: 0.0,
            frame: Vec::with_capacity(FRAME),
            output: [0; 1275],
        })
    }

    fn read<T: cpal::Sample>(&mut self, data: &[T])
    where
        f32: cpal::FromSample<T>,
    {
        if !self.shared.gate.load(Ordering::SeqCst) {
            self.frame.clear();
            self.phase = 0.0;
            self.denoiser.reset();
            self.vad.reset();
            self.smoothed_level = 0.0;
            self.shared.vad_speaking.store(false, Ordering::Relaxed);
            self.shared
                .input_level
                .store(0f32.to_bits(), Ordering::Relaxed);
            return;
        }
        for chunk in data.chunks_exact(self.channels) {
            let mono =
                chunk.iter().map(|v| v.to_sample::<f32>()).sum::<f32>() / self.channels as f32;
            self.phase += self.step;
            while self.phase >= 1.0 {
                self.phase -= 1.0;
                let weight = (1.0 - self.phase / self.step) as f32;
                self.frame
                    .push(self.previous + (mono - self.previous) * weight.clamp(0.0, 1.0));
                if self.frame.len() == FRAME {
                    self.process_frame();
                    self.frame.clear();
                }
            }
            self.previous = mono;
        }
    }

    fn process_frame(&mut self) {
        if self.shared.noise_suppression.load(Ordering::Relaxed) {
            self.denoiser.process_in_place(&mut self.frame);
        } else {
            self.denoiser.reset();
        }
        let level = rms_to_level(&self.frame);
        // Fast attack, gentle release so the UI meter feels responsive yet calm.
        if level >= self.smoothed_level {
            self.smoothed_level = self.smoothed_level * 0.35 + level * 0.65;
        } else {
            self.smoothed_level = self.smoothed_level * 0.78 + level * 0.22;
        }
        self.shared
            .input_level
            .store(self.smoothed_level.to_bits(), Ordering::Relaxed);

        let transmit = self.shared.transmit.load(Ordering::SeqCst);
        let vad_enabled = self.shared.vad_enabled.load(Ordering::Relaxed);
        let threshold = f32::from_bits(self.shared.vad_threshold.load(Ordering::Relaxed));

        if !transmit {
            let _ = self.vad.evaluate(level, true, threshold);
            self.shared
                .vad_speaking
                .store(self.vad.is_active(), Ordering::Relaxed);
            return;
        }

        let decision = self.vad.evaluate(level, vad_enabled, threshold);
        self.shared
            .vad_speaking
            .store(self.vad.is_active(), Ordering::Relaxed);

        let codec = if self.shared.codec.load(Ordering::Relaxed) == 1 {
            CodecType::OpusMusic
        } else {
            CodecType::OpusVoice
        };
        match decision {
            VadDecision::SendFrame => {
                if let Ok(len) = self.encoder.encode_float(&self.frame, &mut self.output) {
                    let _ = self.shared.sender.try_send(OutAudio::new(&AudioData::C2S {
                        id: 0,
                        codec,
                        data: &self.output[..len],
                    }));
                }
            }
            VadDecision::EndOfSpeech => {
                let _ = self.shared.sender.try_send(OutAudio::new(&AudioData::C2S {
                    id: 0,
                    codec,
                    data: &[],
                }));
            }
            VadDecision::Silence => {}
        }
    }
}

struct Renderer {
    handler: Arc<Mutex<AudioHandler<ClientId>>>,
    volume: Arc<AtomicU32>,
    cue: Arc<Mutex<CueBuffer>>,
    channels: usize,
    step: f64,
    position: f64,
    index: usize,
    buffer: [f32; FRAME * 2],
    current: [f32; 2],
    next: [f32; 2],
}
impl Renderer {
    fn new(
        handler: Arc<Mutex<AudioHandler<ClientId>>>,
        volume: Arc<AtomicU32>,
        cue: Arc<Mutex<CueBuffer>>,
        channels: usize,
        rate: u32,
    ) -> Self {
        Self {
            handler,
            volume,
            cue,
            channels,
            step: 48000.0 / rate as f64,
            position: 0.0,
            index: FRAME,
            buffer: [0.0; FRAME * 2],
            current: [0.0; 2],
            next: [0.0; 2],
        }
    }
    fn frame(&mut self) -> [f32; 2] {
        if self.index >= FRAME {
            self.buffer.fill(0.0);
            if let Ok(mut h) = self.handler.lock() {
                h.fill_buffer(&mut self.buffer);
            }
            self.index = 0;
        }
        let mut result = [self.buffer[self.index * 2], self.buffer[self.index * 2 + 1]];
        self.index += 1;
        if let Ok(mut cue) = self.cue.try_lock() {
            let sample = cue.next_sample();
            if sample != 0.0 {
                result[0] += sample;
                result[1] += sample;
            }
        }
        result
    }
    fn fill<T: cpal::Sample + cpal::FromSample<f32>>(&mut self, data: &mut [T]) {
        let volume = f32::from_bits(self.volume.load(Ordering::Relaxed));
        for chunk in data.chunks_exact_mut(self.channels) {
            let p = self.position as f32;
            let stereo = [
                self.current[0] * (1.0 - p) + self.next[0] * p,
                self.current[1] * (1.0 - p) + self.next[1] * p,
            ];
            for (i, sample) in chunk.iter_mut().enumerate() {
                let value = if self.channels == 1 {
                    (stereo[0] + stereo[1]) * 0.5
                } else {
                    stereo[i.min(1)]
                };
                *sample = T::from_sample((value * volume).clamp(-1.0, 1.0));
            }
            self.position += self.step;
            while self.position >= 1.0 {
                self.position -= 1.0;
                self.current = self.next;
                self.next = self.frame();
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn test_capture_shared(
        tx: mpsc::Sender<OutPacket>,
        gate: Arc<AtomicBool>,
        codec: Arc<AtomicU8>,
    ) -> CaptureShared {
        CaptureShared {
            sender: tx,
            gate,
            transmit: Arc::new(AtomicBool::new(true)),
            codec,
            vad_enabled: Arc::new(AtomicBool::new(false)),
            vad_threshold: Arc::new(AtomicU32::new(0.35f32.to_bits())),
            vad_speaking: Arc::new(AtomicBool::new(false)),
            noise_suppression: Arc::new(AtomicBool::new(false)),
            input_level: Arc::new(AtomicU32::new(0f32.to_bits())),
        }
    }

    fn voice_packet(id: u16, encoder: &mut Encoder) -> InAudioBuf {
        use tsproto_packets::packets::Direction;
        let frame: Vec<f32> = (0..FRAME)
            .map(|i| (i as f32 * 440.0 * std::f32::consts::TAU / 48000.0).sin() * 0.1)
            .collect();
        let mut bytes = [0u8; 1275];
        let len = encoder.encode_float(&frame, &mut bytes).unwrap();
        let packet = OutAudio::new(&AudioData::S2C {
            id,
            from: 7,
            codec: CodecType::OpusVoice,
            data: &bytes[..len],
        });
        InAudioBuf::try_new(Direction::S2C, packet.into_vec()).unwrap()
    }

    #[test]
    fn startup_reorders_packets_before_playback() {
        let mut encoder = Encoder::new(
            audiopus::SampleRate::Hz48000,
            audiopus::Channels::Mono,
            audiopus::Application::Voip,
        )
        .unwrap();
        let mut handler = AudioHandler::<ClientId>::new();
        let first = voice_packet(20238, &mut encoder);
        let second = voice_packet(20239, &mut encoder);
        handler.handle_packet(ClientId(7), second).unwrap();
        let mut buffer = [0f32; FRAME * 2];
        handler.fill_buffer(&mut buffer);
        assert!(
            buffer.iter().all(|s| *s == 0.0),
            "Wait for jitter before consuming the first packet"
        );
        handler.handle_packet(ClientId(7), first).unwrap();
        handler
            .handle_packet(ClientId(7), voice_packet(20240, &mut encoder))
            .unwrap();
        handler.fill_buffer(&mut buffer);
        assert!(buffer.iter().map(|s| s * s).sum::<f32>() > 0.01);
    }

    #[test]
    fn realtime_renderer_handles_jitter_wraparound_and_output_rates() {
        for (rate, channels) in [(48000, 2), (44100, 1), (16000, 2)] {
            let mut encoder = Encoder::new(
                audiopus::SampleRate::Hz48000,
                audiopus::Channels::Mono,
                audiopus::Application::Voip,
            )
            .unwrap();
            let mut arrivals = Vec::new();
            for index in 0u16..200 {
                let delay = [5, 0, 1, 0, 3, 0][index as usize % 6];
                arrivals.push((
                    index as usize * 4 + delay,
                    voice_packet(65520u16.wrapping_add(index), &mut encoder),
                ));
            }
            arrivals.sort_by_key(|(tick, _)| *tick);
            let handler = Arc::new(Mutex::new(AudioHandler::<ClientId>::new()));
            let mut renderer = Renderer::new(
                handler.clone(),
                Arc::new(AtomicU32::new(1f32.to_bits())),
                Arc::new(Mutex::new(CueBuffer::default())),
                channels,
                rate,
            );
            let mut arrivals = arrivals.into_iter().peekable();
            let mut voiced_callbacks = 0;
            for tick in 0..840 {
                while arrivals
                    .peek()
                    .map(|(arrival, _)| *arrival <= tick)
                    .unwrap_or(false)
                {
                    let (_, packet) = arrivals.next().unwrap();
                    receive_packet(&mut handler.lock().unwrap(), ClientId(7), packet).unwrap();
                }
                let frames = (tick + 1) * rate as usize / 200 - tick * rate as usize / 200;
                let mut output = vec![0f32; frames * channels];
                renderer.fill(&mut output);
                assert!(output.iter().all(|s| s.is_finite() && s.abs() <= 1.0));
                if (20..800).contains(&tick) && output.iter().map(|s| s * s).sum::<f32>() > 0.01 {
                    voiced_callbacks += 1;
                }
            }
            assert!(
                voiced_callbacks > 740,
                "Continuous speech at {rate} Hz: {voiced_callbacks}/780 audible callbacks"
            );
        }
    }

    #[test]
    fn late_duplicates_are_harmless_and_large_forward_gap_recovers() {
        let mut encoder = Encoder::new(
            audiopus::SampleRate::Hz48000,
            audiopus::Channels::Mono,
            audiopus::Application::Voip,
        )
        .unwrap();
        let mut handler = AudioHandler::<ClientId>::new();
        for id in 100..103 {
            receive_packet(&mut handler, ClientId(7), voice_packet(id, &mut encoder)).unwrap();
        }
        receive_packet(&mut handler, ClientId(8), voice_packet(500, &mut encoder)).unwrap();
        let mut output = [0f32; FRAME * 2];
        handler.fill_buffer(&mut output);
        receive_packet(&mut handler, ClientId(7), voice_packet(100, &mut encoder)).unwrap();
        receive_packet(&mut handler, ClientId(7), voice_packet(102, &mut encoder)).unwrap();
        for id in 300..303 {
            receive_packet(&mut handler, ClientId(7), voice_packet(id, &mut encoder)).unwrap();
        }
        receive_packet(&mut handler, ClientId(7), voice_packet(50, &mut encoder)).unwrap();
        assert!(
            handler.get_queues().contains_key(&ClientId(8)),
            "Recovery must preserve other speakers"
        );
        output.fill(0.0);
        handler.fill_buffer(&mut output);
        assert!(
            output.iter().map(|s| s * s).sum::<f32>() > 0.01,
            "Speech must resume after an ID jump"
        );
        assert!(handler
            .handle_packet(ClientId(7), voice_packet(303, &mut encoder))
            .is_ok());
    }

    #[test]
    fn local_test_tone_uses_playback_volume_and_stops() {
        let cue = Arc::new(Mutex::new(CueBuffer::default()));
        cue.lock().unwrap().play(SoundCue::TestOutput.synthesize());
        let volume = Arc::new(AtomicU32::new(1f32.to_bits()));
        let handler = Arc::new(Mutex::new(AudioHandler::<ClientId>::new()));
        let mut renderer = Renderer::new(handler, volume.clone(), cue.clone(), 2, 48000);
        let mut output = [0f32; FRAME * 2];
        renderer.fill(&mut output);
        assert!(output.iter().map(|s| s * s).sum::<f32>() > 0.01);
        volume.store(0f32.to_bits(), Ordering::Relaxed);
        renderer.fill(&mut output);
        assert!(output.iter().all(|s| *s == 0.0));
        volume.store(1f32.to_bits(), Ordering::Relaxed);
        for _ in 0..41 {
            renderer.fill(&mut output);
        }
        assert!(cue.lock().unwrap().is_idle());
        assert!(output.iter().all(|s| *s == 0.0));
    }

    #[test]
    fn synthesized_cues_are_finite_bounded_and_non_empty() {
        for name in [
            "pttOn",
            "pttOff",
            "channelJoin",
            "channelLeave",
            "deafenOn",
            "deafenOff",
            "connected",
            "disconnected",
            "poke",
            "testOutput",
        ] {
            let cue = SoundCue::from_name(name).expect("valid cue name");
            let samples = cue.synthesize();
            assert!(!samples.is_empty());
            assert!(samples.iter().all(|s| s.is_finite() && s.abs() <= 0.25));
            assert!(samples.iter().map(|s| s * s).sum::<f32>() > 0.01);
        }
        assert!(SoundCue::from_name("unknown").is_none());
    }

    #[test]
    fn vad_gate_holds_tail_and_emits_end_of_speech_once() {
        let mut vad = VadGate::default();
        assert_eq!(vad.evaluate(0.10, true, 0.35), VadDecision::Silence);
        assert!(!vad.is_active());
        // Crossing threshold opens immediately.
        assert_eq!(vad.evaluate(0.45, true, 0.35), VadDecision::SendFrame);
        assert!(vad.is_active());
        // Hysteresis keeps it open slightly below open threshold.
        assert_eq!(vad.evaluate(0.32, true, 0.35), VadDecision::SendFrame);
        // Dropping to silence holds for VAD_HOLD_FRAMES frames before EndOfSpeech.
        for _ in 0..VAD_HOLD_FRAMES {
            assert_eq!(vad.evaluate(0.05, true, 0.35), VadDecision::SendFrame);
        }
        assert_eq!(vad.evaluate(0.05, true, 0.35), VadDecision::EndOfSpeech);
        assert!(!vad.is_active());
        // Subsequent silence stays silent without repeating EndOfSpeech.
        assert_eq!(vad.evaluate(0.05, true, 0.35), VadDecision::Silence);
    }

    #[test]
    fn capture_vad_suppresses_silence_and_transmits_speech() {
        let (tx, mut rx) = mpsc::channel(32);
        let gate = Arc::new(AtomicBool::new(true));
        let shared = test_capture_shared(tx, gate, Arc::new(AtomicU8::new(0)));
        shared.vad_enabled.store(true, Ordering::Relaxed);
        shared
            .vad_threshold
            .store(0.35f32.to_bits(), Ordering::Relaxed);
        let level_ref = shared.input_level.clone();
        let speaking_ref = shared.vad_speaking.clone();
        let mut c = Capture::new(shared, 1, 48000).unwrap();

        // Pure silence produces zero packets.
        c.read(&vec![0.0f32; FRAME]);
        assert!(rx.try_recv().is_err());
        assert!(!speaking_ref.load(Ordering::Relaxed));

        // Loud voice activates VAD and emits encoded packets.
        let loud: Vec<f32> = (0..FRAME)
            .map(|i| (i as f32 * 440.0 * std::f32::consts::TAU / 48000.0).sin() * 0.2)
            .collect();
        c.read(&loud);
        assert!(rx.try_recv().is_ok());
        assert!(speaking_ref.load(Ordering::Relaxed));
        assert!(f32::from_bits(level_ref.load(Ordering::Relaxed)) > 0.35);
    }

    #[test]
    fn capture_packets_decode_and_mix_for_both_opus_codecs() {
        use tsproto_packets::packets::Direction;
        for music in [false, true] {
            let (tx, mut rx) = mpsc::channel(8);
            let gate = Arc::new(AtomicBool::new(true));
            let codec = Arc::new(AtomicU8::new(if music { 1 } else { 0 }));
            let mut capture = Capture::new(test_capture_shared(tx, gate, codec), 1, 48000).unwrap();
            let mut handler = AudioHandler::<ClientId>::new();
            for id in 0..6 {
                let frame: Vec<f32> = (0..FRAME)
                    .map(|i| ((i as f32 / 48000.0) * 440.0 * std::f32::consts::TAU).sin() * 0.1)
                    .collect();
                capture.read(&frame);
                let packet = rx.try_recv().unwrap();
                let incoming = InAudioBuf::try_new(Direction::C2S, packet.into_vec()).unwrap();
                if let AudioData::C2S { codec, data, .. } = incoming.data().data() {
                    assert_eq!(
                        *codec,
                        if music {
                            CodecType::OpusMusic
                        } else {
                            CodecType::OpusVoice
                        }
                    );
                    let server = OutAudio::new(&AudioData::S2C {
                        id,
                        from: 7,
                        codec: *codec,
                        data,
                    });
                    handler
                        .handle_packet(
                            ClientId(7),
                            InAudioBuf::try_new(Direction::S2C, server.into_vec()).unwrap(),
                        )
                        .unwrap();
                } else {
                    panic!("Expected client voice packet");
                }
            }
            let mut energy = 0f32;
            for _ in 0..8 {
                let mut buffer = [0f32; FRAME * 2];
                handler.fill_buffer(&mut buffer);
                assert!(buffer.iter().all(|s| s.is_finite()));
                energy += buffer.iter().map(|s| s * s).sum::<f32>();
            }
            assert!(
                energy > 0.01,
                "Encoded voice must decode to audible, finite PCM"
            );
        }
    }

    #[test]
    fn muted_capture_emits_nothing_then_encodes_exact_frames() {
        let (tx, mut rx) = mpsc::channel(8);
        let gate = Arc::new(AtomicBool::new(false));
        let mut c = Capture::new(
            test_capture_shared(tx, gate.clone(), Arc::new(AtomicU8::new(0))),
            2,
            48000,
        )
        .unwrap();
        c.read(&vec![0.1f32; FRAME * 2]);
        assert!(rx.try_recv().is_err());
        gate.store(true, Ordering::SeqCst);
        c.read(&vec![0.1f32; 500 * 2]);
        assert!(rx.try_recv().is_err());
        c.read(&vec![0.1f32; 460 * 2]);
        assert!(rx.try_recv().is_ok());
    }

    #[test]
    fn resamples_44100_and_discards_partial_frame_on_mute() {
        let (tx, mut rx) = mpsc::channel(8);
        let gate = Arc::new(AtomicBool::new(true));
        let mut c = Capture::new(
            test_capture_shared(tx, gate.clone(), Arc::new(AtomicU8::new(0))),
            1,
            44100,
        )
        .unwrap();
        c.read(&vec![0.05f32; 500]);
        assert!(rx.try_recv().is_err());
        gate.store(false, Ordering::SeqCst);
        c.read(&[0.05f32; 10]);
        gate.store(true, Ordering::SeqCst);
        c.read(&vec![0.05f32; 500]);
        assert!(
            rx.try_recv().is_err(),
            "Samples before mute must not combine with later speech"
        );
        c.read(&vec![0.05f32; 441]);
        assert!(rx.try_recv().is_ok());
    }

    #[test]
    fn sanitize_volume_clamps_and_handles_non_finite() {
        assert_eq!(sanitize_volume(-0.5), 0.0);
        assert_eq!(sanitize_volume(0.75), 0.75);
        assert_eq!(sanitize_volume(2.5), 1.5);
        assert_eq!(sanitize_volume(f32::NAN), 1.0);
        assert_eq!(sanitize_volume(f32::INFINITY), 1.0);
        assert_eq!(sanitize_client_volume(-1.0), 0.0);
        assert_eq!(sanitize_client_volume(1.75), 1.75);
        assert_eq!(sanitize_client_volume(3.5), 2.0);
        assert_eq!(sanitize_client_volume(f32::NAN), 1.0);
        assert_eq!(sanitize_vad_threshold(0.0), 0.05);
        assert_eq!(sanitize_vad_threshold(1.5), 0.95);
        assert_eq!(sanitize_vad_threshold(f32::NAN), 0.35);
    }

    #[test]
    fn per_client_volume_scales_and_mutes_independently() {
        let mut encoder = Encoder::new(
            audiopus::SampleRate::Hz48000,
            audiopus::Channels::Mono,
            audiopus::Application::Voip,
        )
        .unwrap();
        let (tx, _rx) = mpsc::channel(4);
        let mut audio = Audio::new(tx, None, None);
        audio.set_client_volume(ClientId(7), 0.0);
        assert_eq!(audio.client_volume(ClientId(7)), 0.0);
        for id in 1..4 {
            audio
                .receive(ClientId(7), voice_packet(id, &mut encoder))
                .unwrap();
        }
        let mut buffer = [0f32; FRAME * 2];
        audio.handler.lock().unwrap().fill_buffer(&mut buffer);
        assert!(
            buffer.iter().all(|s| *s == 0.0),
            "Locally muted client must stay silent"
        );

        audio.set_client_volume(ClientId(7), 1.8);
        assert_eq!(audio.client_volume(ClientId(7)), 1.8);
        for id in 10..14 {
            audio
                .receive(ClientId(7), voice_packet(id, &mut encoder))
                .unwrap();
        }
        buffer.fill(0.0);
        audio.handler.lock().unwrap().fill_buffer(&mut buffer);
        assert!(buffer.iter().map(|s| s * s).sum::<f32>() > 0.02);
    }

    #[test]
    fn capture_rejects_zero_channels_or_sample_rate() {
        let (tx, _rx) = mpsc::channel(1);
        let gate = Arc::new(AtomicBool::new(false));
        let codec = Arc::new(AtomicU8::new(0));
        assert!(Capture::new(
            test_capture_shared(tx.clone(), gate.clone(), codec.clone()),
            0,
            48000
        )
        .is_err());
        assert!(Capture::new(test_capture_shared(tx, gate, codec), 1, 0).is_err());
    }

    #[test]
    fn noise_suppressor_attenuates_steady_noise_and_keeps_output_bounded() {
        let mut suppressor = NoiseSuppressor::new();
        let mut seed: u32 = 0x1234_5678;
        let mut next_noise = || {
            seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            let unit = (seed as f32 / u32::MAX as f32) * 2.0 - 1.0;
            unit * 0.04
        };
        let mut input_energy = 0.0f32;
        let mut output_energy = 0.0f32;
        for step in 0..30 {
            let mut frame: Vec<f32> = (0..FRAME).map(|_| next_noise()).collect();
            let frame_in_energy: f32 = frame.iter().map(|s| s * s).sum();
            suppressor.process_in_place(&mut frame);
            assert!(frame.iter().all(|s| s.is_finite() && s.abs() <= 1.0));
            if step >= 15 {
                input_energy += frame_in_energy;
                output_energy += frame.iter().map(|s| s * s).sum::<f32>();
            }
        }
        assert!(
            output_energy < input_energy * 0.4,
            "RNNoise should significantly attenuate stationary broadband noise (in={input_energy}, out={output_energy})"
        );
    }
}
