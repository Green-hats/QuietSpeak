mod audio;
mod chat;

use anyhow::{anyhow, Context, Result};
use audio::SoundCue;
use chat::{ChatDelivery, PendingChat};
use futures::StreamExt;
use serde::Deserialize;
use serde_json::{json, Value};
use std::{
    collections::{HashMap, VecDeque},
    ffi::{CStr, CString},
    os::raw::c_char,
    sync::{atomic::Ordering, Mutex, OnceLock},
    time::{Duration, Instant},
};
use tokio::sync::mpsc;
use tsclientlib::{
    prelude::*, ChannelId, ClientId, Codec, Connection, DisconnectOptions, Identity, MessageTarget,
    StreamItem,
};
use tsproto_packets::packets::{AudioData, OutAudio};

static EVENTS: OnceLock<Mutex<VecDeque<Value>>> = OnceLock::new();
static COMMANDS: OnceLock<mpsc::UnboundedSender<Command>> = OnceLock::new();

pub(crate) fn emit(event: Value) {
    let queue = EVENTS.get_or_init(|| Mutex::new(VecDeque::new()));
    if let Ok(mut q) = queue.lock() {
        // A blocked UI must not cause unbounded growth. Coalesce superseded snapshots & levels.
        let kind = event["type"].as_str();
        if kind == Some("snapshot") || kind == Some("inputLevel") {
            q.retain(|e| e["type"].as_str() != kind);
        }
        if q.len() >= 512 {
            q.pop_front();
        }
        q.push_back(event);
    }
}

#[derive(Debug, Deserialize)]
#[serde(tag = "op", rename_all = "camelCase")]
enum Command {
    Connect {
        address: String,
        nickname: String,
        #[serde(default)]
        password: String,
        identity: Option<String>,
    },
    Disconnect,
    Join {
        channel: u64,
        #[serde(default)]
        password: String,
    },
    Chat {
        text: String,
    },
    PrivateChat {
        client: u16,
        text: String,
    },
    Poke {
        client: u16,
        text: String,
    },
    Audio {
        microphone: bool,
        deafened: bool,
        #[serde(default = "one")]
        volume: f32,
        #[serde(default, rename = "vadEnabled")]
        vad_enabled: bool,
        #[serde(default = "default_vad_threshold", rename = "vadThreshold")]
        vad_threshold: f32,
        #[serde(default, rename = "noiseSuppression")]
        noise_suppression: bool,
    },
    TestOutput {
        #[serde(default = "one")]
        volume: f32,
    },
    PlayCue {
        cue: String,
        #[serde(default = "one")]
        volume: f32,
    },
    InputMonitor {
        enabled: bool,
        #[serde(default = "default_vad_threshold", rename = "vadThreshold")]
        vad_threshold: f32,
        #[serde(default, rename = "noiseSuppression")]
        noise_suppression: bool,
    },
    ListDevices,
    AudioDevices {
        input: Option<String>,
        output: Option<String>,
    },
    ClientVolume {
        client: u16,
        volume: f32,
    },
}
fn one() -> f32 {
    1.0
}
fn default_vad_threshold() -> f32 {
    0.35
}

#[derive(Debug, Default, PartialEq, Eq)]
struct MuteSync {
    synced: Option<(bool, bool)>,
}

impl MuteSync {
    fn reset(&mut self) {
        self.synced = None;
    }

    fn pending_update(&self, requested_mic: bool, deafened: bool) -> Option<(bool, bool)> {
        let desired = (!requested_mic, deafened);
        (self.synced != Some(desired)).then_some(desired)
    }

    fn mark_synced(&mut self, state: (bool, bool)) {
        self.synced = Some(state);
    }
}

#[no_mangle]
pub extern "C" fn qs_initialize() {
    COMMANDS.get_or_init(|| {
        let (tx, mut rx) = mpsc::unbounded_channel();
        std::thread::Builder::new()
            .name("QuietSpeak protocol".into())
            .spawn(move || {
                let runtime = match tokio::runtime::Builder::new_current_thread()
                    .enable_all()
                    .build()
                {
                    Ok(r) => r,
                    Err(e) => {
                        emit(json!({"type":"fatal","message":e.to_string()}));
                        return;
                    }
                };
                runtime.block_on(async {
                    let mut preferred_input: Option<String> = None;
                    let mut preferred_output: Option<String> = None;
                    let mut offline_monitor: Option<audio::Audio> = None;
                    let mut monitor_tick = tokio::time::interval(Duration::from_millis(60));
                    monitor_tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);

                    loop {
                        if let Some(monitor) = offline_monitor.as_mut() {
                            tokio::select! {
                                cmd = rx.recv() => {
                                    let Some(command) = cmd else { break; };
                                    if handle_offline_command(
                                        command,
                                        &mut preferred_input,
                                        &mut preferred_output,
                                        &mut offline_monitor,
                                        &mut rx,
                                    ).await {
                                        break;
                                    }
                                }
                                _ = monitor_tick.tick() => {
                                    emit(json!({
                                        "type": "inputLevel",
                                        "level": monitor.current_input_level(),
                                        "active": monitor.is_vad_speaking()
                                    }));
                                }
                            }
                        } else {
                            let Some(command) = rx.recv().await else {
                                break;
                            };
                            if handle_offline_command(
                                command,
                                &mut preferred_input,
                                &mut preferred_output,
                                &mut offline_monitor,
                                &mut rx,
                            )
                            .await
                            {
                                break;
                            }
                        }
                    }
                });
            })
            .expect("Cannot create protocol thread");
        tx
    });
}

async fn handle_offline_command(
    command: Command,
    preferred_input: &mut Option<String>,
    preferred_output: &mut Option<String>,
    offline_monitor: &mut Option<audio::Audio>,
    rx: &mut mpsc::UnboundedReceiver<Command>,
) -> bool {
    match command {
        Command::Connect {
            address,
            nickname,
            password,
            identity,
        } => {
            *offline_monitor = None;
            if let Err(e) = session(
                address,
                nickname,
                password,
                identity,
                preferred_input,
                preferred_output,
                rx,
            )
            .await
            {
                emit(json!({"type":"error", "message":friendly_session_error(&e)}));
            }
            emit(json!({"type":"disconnected"}));
        }
        Command::TestOutput { volume } => {
            audio::play_cue_offline(SoundCue::TestOutput, volume, preferred_output.clone());
        }
        Command::PlayCue { cue, volume } => {
            if let Some(kind) = SoundCue::from_name(&cue) {
                audio::play_cue_offline(kind, volume, preferred_output.clone());
            }
        }
        Command::InputMonitor {
            enabled,
            vad_threshold,
            noise_suppression,
        } => {
            if enabled {
                if let Some(monitor) = offline_monitor.as_mut() {
                    monitor.set_vad(true, vad_threshold);
                    monitor.set_noise_suppression(noise_suppression);
                } else {
                    let (tx, _rx) = mpsc::channel(1);
                    let mut monitor =
                        audio::Audio::new(tx, preferred_input.clone(), preferred_output.clone());
                    monitor.set_vad(true, vad_threshold);
                    monitor.set_noise_suppression(noise_suppression);
                    if monitor.set_capture_mode(true, false).is_ok() {
                        *offline_monitor = Some(monitor);
                    }
                }
            } else {
                *offline_monitor = None;
                emit(json!({"type": "inputLevel", "level": 0.0, "active": false}));
            }
        }
        Command::ListDevices => {
            emit(audio::list_devices());
        }
        Command::AudioDevices { input, output } => {
            *preferred_input = input.filter(|s| !s.trim().is_empty());
            *preferred_output = output.filter(|s| !s.trim().is_empty());
            if let Some(monitor) = offline_monitor.as_mut() {
                let _ = monitor.set_devices(
                    preferred_input.clone(),
                    preferred_output.clone(),
                    true,
                    false,
                );
            }
            emit(audio::list_devices());
        }
        _ => {}
    }
    false
}

/// The caller owns the UTF-8 C string and keeps it alive for this call only.
///
/// # Safety
/// A non-null pointer must refer to a readable, NUL-terminated string for the
/// duration of this call. The input is borrowed and is never freed by Rust.
#[no_mangle]
pub unsafe extern "C" fn qs_command(command: *const c_char) {
    if command.is_null() {
        return;
    }
    qs_initialize();
    let command = match CStr::from_ptr(command)
        .to_str()
        .ok()
        .and_then(|s| serde_json::from_str::<Command>(s).ok())
    {
        Some(c) => c,
        None => {
            emit(json!({"type":"error","message":"无效的客户端命令"}));
            return;
        }
    };
    if let Some(tx) = COMMANDS.get() {
        let _ = tx.send(command);
    }
}

/// Returns an owned JSON array. Always release it using qs_free_string.
#[no_mangle]
pub extern "C" fn qs_poll() -> *mut c_char {
    let queue = EVENTS.get_or_init(|| Mutex::new(VecDeque::new()));
    let items: Vec<_> = queue
        .lock()
        .map(|mut q| q.drain(..).collect())
        .unwrap_or_default();
    CString::new(serde_json::to_string(&items).unwrap_or_else(|_| "[]".into()))
        .unwrap()
        .into_raw()
}
#[no_mangle]
/// Release an owned string returned by `qs_poll`.
///
/// # Safety
/// A non-null pointer must have been returned by `qs_poll` and must not have
/// been freed previously. The caller must stop using the string after this call.
pub unsafe extern "C" fn qs_free_string(value: *mut c_char) {
    if !value.is_null() {
        drop(CString::from_raw(value));
    }
}

fn c_json(value: Value) -> *mut c_char {
    CString::new(serde_json::to_string(&value).unwrap_or_else(|_| "{}".into()))
        .unwrap()
        .into_raw()
}

fn parse_identity_input(raw: &str) -> Result<Identity> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err(anyhow!("身份内容为空"));
    }
    if let Ok(id) = serde_json::from_str::<Identity>(trimmed) {
        return Ok(id);
    }
    for line in trimmed.lines() {
        let line = line.trim();
        if let Some((key, value)) = line.split_once('=') {
            if key.trim().eq_ignore_ascii_case("identity") {
                let candidate = value.trim().trim_matches('"').trim_matches('\'').trim();
                if let Ok(id) = Identity::new_from_str(candidate) {
                    return Ok(id);
                }
            }
        }
    }
    Identity::new_from_str(trimmed)
        .map_err(|_| anyhow!("无法识别的身份文件，支持 TS3 .ini 或轻语身份备份"))
}

fn export_identity_ini(identity: &Identity) -> String {
    format!(
        "[Identity]\nid=QuietSpeak\nidentity=\"{}V{}\"\nnickname=QuietSpeak\n",
        identity.counter(),
        identity.key().to_ts_obfuscated()
    )
}

/// Inspects a saved JSON identity string and returns its UID and security level.
///
/// # Safety
/// `saved` must be null or a readable NUL-terminated UTF-8 C string for this call.
#[no_mangle]
pub unsafe extern "C" fn qs_identity_inspect(saved: *const c_char) -> *mut c_char {
    let text = if saved.is_null() {
        ""
    } else {
        CStr::from_ptr(saved).to_str().unwrap_or("")
    };
    if text.trim().is_empty() {
        return c_json(json!({"ok": false}));
    }
    match serde_json::from_str::<Identity>(text) {
        Ok(id) => c_json(json!({
            "ok": true,
            "uid": id.key().to_pub().get_uid(),
            "level": id.level()
        })),
        Err(_) => c_json(json!({"ok": false})),
    }
}

/// Imports an identity from a TS3 `.ini`, raw identity string, or QuietSpeak JSON backup.
///
/// # Safety
/// `raw` must be null or a readable NUL-terminated UTF-8 C string for this call.
#[no_mangle]
pub unsafe extern "C" fn qs_identity_import(raw: *const c_char) -> *mut c_char {
    let text = if raw.is_null() {
        ""
    } else {
        CStr::from_ptr(raw).to_str().unwrap_or("")
    };
    match parse_identity_input(text) {
        Ok(id) => match serde_json::to_string(&id) {
            Ok(serialized) => c_json(json!({
                "ok": true,
                "identity": serialized,
                "uid": id.key().to_pub().get_uid(),
                "level": id.level()
            })),
            Err(e) => c_json(json!({"ok": false, "error": e.to_string()})),
        },
        Err(e) => c_json(json!({"ok": false, "error": e.to_string()})),
    }
}

/// Exports a saved identity (or creates one if empty) in official TS3 `.ini` format.
///
/// # Safety
/// `saved` must be null or a readable NUL-terminated UTF-8 C string for this call.
#[no_mangle]
pub unsafe extern "C" fn qs_identity_export(saved: *const c_char) -> *mut c_char {
    let text = if saved.is_null() {
        ""
    } else {
        CStr::from_ptr(saved).to_str().unwrap_or("")
    };
    let identity = if text.trim().is_empty() {
        Identity::create()
    } else {
        match serde_json::from_str::<Identity>(text) {
            Ok(id) => id,
            Err(_) => return c_json(json!({"ok": false, "error": "当前身份无法读取"})),
        }
    };
    let serialized = match serde_json::to_string(&identity) {
        Ok(s) => s,
        Err(e) => return c_json(json!({"ok": false, "error": e.to_string()})),
    };
    c_json(json!({
        "ok": true,
        "ini": export_identity_ini(&identity),
        "identity": serialized,
        "uid": identity.key().to_pub().get_uid(),
        "level": identity.level()
    }))
}

async fn session(
    address: String,
    nickname: String,
    password: String,
    saved: Option<String>,
    preferred_input: &mut Option<String>,
    preferred_output: &mut Option<String>,
    rx: &mut mpsc::UnboundedReceiver<Command>,
) -> Result<()> {
    let identity = match saved {
        Some(s) if !s.is_empty() => {
            serde_json::from_str::<Identity>(&s).context("保存的身份无法读取，请检查钥匙串")?
        }
        _ => Identity::create(),
    };
    emit(json!({"type":"identity", "value":serde_json::to_string(&identity)?}));
    let mut con = Connection::build(address)
        .name(nickname.clone())
        .password(password)
        .identity(identity)
        .input_muted(true)
        .output_muted(false)
        .connect()?;
    let (audio_tx, mut audio_rx) = mpsc::channel(5);
    let mut audio = audio::Audio::new(audio_tx, preferred_input.clone(), preferred_output.clone());
    let mut connected = false;
    let mut subscribing = false;
    let mut connecting_since = Instant::now();
    let mut requested_mic = false;
    let mut deafened = false;
    let mut vad_enabled = false;
    let mut monitor_enabled = false;
    let mut last_vad_speaking = false;
    let mut mute_sync = MuteSync::default();
    let mut chat_delivery = ChatDelivery::default();
    let mut speakers: HashMap<ClientId, Instant> = HashMap::new();
    let mut heartbeat = tokio::time::interval(Duration::from_millis(250));
    let mut meter_tick = tokio::time::interval(Duration::from_millis(60));
    meter_tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    let mut tick_count: u64 = 0;

    loop {
        let need_meter_tick = monitor_enabled || (requested_mic && vad_enabled);
        tokio::select! {
            cmd = rx.recv() => {
                let Some(cmd) = cmd else { break; };
                match cmd {
                    Command::Disconnect => break,
                    Command::Connect{..} => emit(json!({"type":"error","message":"请先断开当前连接"})),
                    Command::TestOutput{volume} => {
                        if let Err(e) = audio.test_output(volume) {
                            emit(json!({"type":"audioError","message":format!("无法测试扬声器：{e:#}")}));
                        }
                    },
                    Command::PlayCue{cue, volume} => {
                        if let Some(kind) = SoundCue::from_name(&cue) {
                            let _ = audio.play_cue(kind, Some(volume));
                        }
                    },
                    Command::InputMonitor{enabled, vad_threshold, noise_suppression} => {
                        monitor_enabled = enabled;
                        audio.set_vad(vad_enabled, vad_threshold);
                        audio.set_noise_suppression(noise_suppression);
                        let capture_wanted = requested_mic || monitor_enabled;
                        if capture_wanted {
                            if let Err(e) = audio.set_capture_mode(true, requested_mic) {
                                monitor_enabled = false;
                                if requested_mic {
                                    requested_mic = false;
                                    emit(json!({"type":"audioError","capture":true,"message":format!("无法开启麦克风：{e:#}")}));
                                }
                            }
                        } else {
                            let _ = audio.set_capture_mode(false, false);
                            emit(json!({"type":"inputLevel","level":0.0,"active":false}));
                        }
                    },
                    Command::ListDevices => {
                        emit(audio::list_devices());
                    },
                    Command::AudioDevices{input, output} => {
                        *preferred_input = input.filter(|s| !s.trim().is_empty());
                        *preferred_output = output.filter(|s| !s.trim().is_empty());
                        let capture_wanted = requested_mic || monitor_enabled;
                        if let Err(e) = audio.set_devices(
                            preferred_input.clone(),
                            preferred_output.clone(),
                            capture_wanted,
                            requested_mic,
                        ) {
                            emit(json!({"type":"audioError","message":format!("切换音频设备失败：{e:#}")}));
                        } else {
                            emit(json!({"type":"audioRecovered"}));
                        }
                        emit(audio::list_devices());
                    },
                    Command::ClientVolume{client, volume} => {
                        audio.set_client_volume(ClientId(client), volume);
                    },
                    Command::Join{channel,password} => {
                        let result: Result<()> = (|| {
                            let s = con.get_state()?;
                            let own = s.clients.get(&s.own_client).context("尚未连接")?;
                            own.client_move(ChannelId(channel)).set_password(&password).send_with_result(&mut con)?;
                            Ok(())
                        })();
                        if let Err(e) = result { emit(json!({"type":"error","message":e.to_string()})); }
                    },
                    Command::Chat{text} => {
                        let result: Result<()> = (|| {
                            if text.trim().is_empty() || text.len()>1024 { return Err(anyhow!("消息需要在 1–1024 字节以内")); }
                            let s = con.get_state()?;
                            let own = s.clients.get(&s.own_client).context("尚未连接")?;
                            let chat = PendingChat{
                                text:text.clone(),
                                channel:own.channel.0,
                                nickname:own.name.clone(),
                                own:own.id.0,
                                scope:"channel",
                                target_client:None,
                                target_name:None,
                            };
                            let handle = s.send_message(MessageTarget::Channel,&text).send_with_result(&mut con)?;
                            chat_delivery.track(handle,chat);
                            Ok(())
                        })();
                        if let Err(e) = result { emit(json!({"type":"error","message":e.to_string()})); }
                    },
                    Command::PrivateChat{client, text} => {
                        let result: Result<()> = (|| {
                            if text.trim().is_empty() || text.len()>1024 { return Err(anyhow!("消息需要在 1–1024 字节以内")); }
                            let s = con.get_state()?;
                            let own = s.clients.get(&s.own_client).context("尚未连接")?;
                            let target_id = ClientId(client);
                            let target_name = s.clients.get(&target_id).map(|c| c.name.clone()).unwrap_or_else(|| format!("#{client}"));
                            let chat = PendingChat{
                                text:text.clone(),
                                channel:own.channel.0,
                                nickname:own.name.clone(),
                                own:own.id.0,
                                scope:"private",
                                target_client:Some(client),
                                target_name:Some(target_name),
                            };
                            let handle = s.send_message(MessageTarget::Client(target_id), &text).send_with_result(&mut con)?;
                            chat_delivery.track(handle, chat);
                            Ok(())
                        })();
                        if let Err(e) = result { emit(json!({"type":"error","message":e.to_string()})); }
                    },
                    Command::Poke{client, text} => {
                        let result: Result<()> = (|| {
                            if text.len() > 100 { return Err(anyhow!("戳一下附言需在 100 字节以内")); }
                            let s = con.get_state()?;
                            let target_id = ClientId(client);
                            let target = s.clients.get(&target_id).context("该成员已离线")?;
                            let target_name = target.name.clone();
                            target.poke(&text).send_with_result(&mut con)?;
                            emit(json!({"type":"pokeSent","target":target_name,"text":text}));
                            Ok(())
                        })();
                        if let Err(e) = result { emit(json!({"type":"error","message":e.to_string()})); }
                    },
                    Command::Audio{microphone, deafened:new_deaf, volume, vad_enabled: new_vad, vad_threshold, noise_suppression} => {
                        audio.volume.store(audio::sanitize_volume(volume).to_bits(),Ordering::Relaxed);
                        vad_enabled = new_vad;
                        audio.set_vad(vad_enabled, vad_threshold);
                        audio.set_noise_suppression(noise_suppression);
                        let was_mic = requested_mic;
                        let was_deaf = deafened;
                        deafened = new_deaf;
                        if !was_deaf && deafened {
                            audio.reset();
                        }
                        let opus = con.get_state().ok().and_then(|s| s.clients.get(&s.own_client)
                            .and_then(|c| s.channels.get(&c.channel))).map(|c|matches!(c.codec,Codec::OpusVoice|Codec::OpusMusic)).unwrap_or(false);
                        requested_mic = microphone && !deafened;
                        if requested_mic && !opus {
                            requested_mic = false;
                            emit(json!({"type":"audioError","capture":true,"message":"当前频道使用旧版编码，第一版仅支持 Opus 语音频道"}));
                        }
                        let capture_wanted = requested_mic || monitor_enabled;
                        if was_mic && !requested_mic {
                            let _ = audio.set_capture_mode(capture_wanted, false);
                            while audio_rx.try_recv().is_ok() {}
                            if last_vad_speaking {
                                last_vad_speaking = false;
                                emit(json!({"type":"vadState","active":false}));
                            }
                            if connected && con.can_send_audio() {
                                let eos = OutAudio::new(&AudioData::C2S {
                                    id: 0,
                                    codec: audio.current_codec(),
                                    data: &[],
                                });
                                let _ = con.send_audio(eos);
                            }
                        } else if requested_mic {
                            if let Err(e) = audio.set_capture_mode(true, true) {
                                requested_mic = false;
                                let _ = audio.set_capture_mode(monitor_enabled, false);
                                while audio_rx.try_recv().is_ok() {}
                                emit(json!({"type":"audioError","capture":true,"message":format!("无法开启麦克风：{e:#}")}));
                            }
                        } else if !capture_wanted && audio.is_capturing() {
                            let _ = audio.set_capture_mode(false, false);
                            while audio_rx.try_recv().is_ok() {}
                        }
                        if connected {
                            if let Some((input_muted, output_muted)) =
                                mute_sync.pending_update(requested_mic, deafened)
                            {
                                if let Ok(state) = con.get_state() {
                                    match state
                                        .client_update()
                                        .set_input_muted(input_muted)
                                        .set_output_muted(output_muted)
                                        .send_with_result(&mut con)
                                    {
                                        Ok(_) => mute_sync.mark_synced((input_muted, output_muted)),
                                        Err(e) => emit(json!({"type":"error","message":e.to_string()})),
                                    }
                                }
                            }
                        }
                        if requested_mic != was_mic || deafened != was_deaf {
                            emit(json!({"type":"audioState","microphone":requested_mic,"deafened":deafened}));
                        }
                    },
                }
            },
            packet = audio_rx.recv() => {
                if let Some(packet) = packet {
                    if requested_mic && !deafened && connected && con.can_send_audio() {
                        if let Err(e) = con.send_audio(packet) {emit(json!({"type":"audioError","message":e.to_string()}));}
                    }
                }
            },
            event = async { con.events().next().await } => {
                let Some(event) = event else {break;};
                match event? {
                    StreamItem::BookEvents(events) => {
                        if !connected && con.get_state().is_ok() {
                            connected = true;
                            emit(json!({"type":"connected"}));
                            if let Err(e) = audio.start_playback() {emit(json!({"type":"audioError","message":format!("无法播放语音：{e:#}")}));}
                        }
                        if connected && !subscribing {
                            subscribing = true;
                            con.get_state()?.server.set_subscribed(true).send_with_result(&mut con)?;
                        }
                        for event in events {
                            let channel = con.get_state().ok().and_then(|s|s.clients.get(&s.own_client)).map(|c|c.channel.0).unwrap_or(0);
                            let own = con.get_state().ok().map(|s|s.own_client);
                            if let Some(message) = chat::notification(event,own,channel) {emit(message);}
                        }
                        publish_snapshot(&con,&audio);
                    },
                    StreamItem::Audio(packet) => {
                        let from = match packet.data().data() {AudioData::S2C{from,..}|AudioData::S2CWhisper{from,..}=>ClientId(*from),_=>continue};
                        if !deafened && con.can_receive_audio() {
                            if speakers.get(&from).map(|t| t.elapsed()>Duration::from_millis(150)).unwrap_or(true) {
                                emit(json!({"type":"speaking","client":from.0}));
                                speakers.insert(from,Instant::now());
                            }
                            if let Err(e) = audio.receive(from,packet) {emit(json!({"type":"audioError","message":format!("音频解码失败：{e}")}));}
                        }
                    },
                    StreamItem::IdentityLevelIncreasing(level) => emit(json!({"type":"status","message":format!("正在提升身份安全等级至 {level}…")})),
                    StreamItem::IdentityLevelIncreased => {
                        if let Some(id)=con.get_options().get_identity() {emit(json!({"type":"identity","value":serde_json::to_string(id)?}));}
                    },
                    StreamItem::DisconnectedTemporarily(_) => {
                        connected = false;
                        subscribing = false;
                        connecting_since = Instant::now();
                        requested_mic = false;
                        if last_vad_speaking {
                            last_vad_speaking = false;
                            emit(json!({"type":"vadState","active":false}));
                        }
                        mute_sync.reset();
                        speakers.clear();
                        audio.set_capture_mode(monitor_enabled, false)?;
                        while audio_rx.try_recv().is_ok() {}
                        audio.reset();
                        chat_delivery.clear();
                        emit(json!({"type":"reconnecting"}));
                    },
                    StreamItem::MessageResult(handle,result) => {
                        if let Some(message) = chat_delivery.complete(handle,result.is_ok()) {emit(message);}
                        if let Err(e) = result {emit(json!({"type":"error","message":format!("服务器拒绝操作：{e}")}));}
                    },
                    StreamItem::AudioChange(_) => {
                        if !con.can_receive_audio() {audio.reset();}
                        emit(json!({"type":"talkPermission","allowed":con.can_send_audio()}));
                    },
                    _ => {},
                }
            },
            _ = meter_tick.tick(), if need_meter_tick => {
                let vad_now = requested_mic && vad_enabled && audio.is_vad_speaking();
                if vad_now != last_vad_speaking {
                    last_vad_speaking = vad_now;
                    emit(json!({"type":"vadState","active":vad_now}));
                }
                if monitor_enabled {
                    emit(json!({
                        "type":"inputLevel",
                        "level":audio.current_input_level(),
                        "active":audio.is_vad_speaking()
                    }));
                }
            },
            _ = heartbeat.tick() => {
                tick_count = tick_count.wrapping_add(1);
                if !connected && connecting_since.elapsed()>Duration::from_secs(30) {return Err(anyhow!("连接超时，请检查地址、UDP 端口和服务器状态"));}
                if connected {
                    audio.poll_recovery(
                        tick_count.is_multiple_of(4),
                        requested_mic || monitor_enabled,
                        requested_mic,
                    );
                }
            },
        }
    }
    let was_mic = requested_mic;
    audio.set_capture_mode(false, false)?;
    while audio_rx.try_recv().is_ok() {}
    if was_mic && connected && con.can_send_audio() {
        let eos = OutAudio::new(&AudioData::C2S {
            id: 0,
            codec: audio.current_codec(),
            data: &[],
        });
        let _ = con.send_audio(eos);
    }
    audio.reset();
    if con.disconnect(DisconnectOptions::new()).is_ok() {
        let _ = tokio::time::timeout(Duration::from_secs(2), async {
            while con.events().next().await.is_some() {}
        })
        .await;
    }
    Ok(())
}

fn friendly_session_error(error: &anyhow::Error) -> String {
    friendly_error_text(&format!("{error:#}"))
}

fn friendly_error_text(raw: &str) -> String {
    let lower = raw.to_ascii_lowercase();
    if lower.contains("no route to host") || lower.contains("hostunreachable") {
        return "无法连接服务器：网络不可达，请检查代理或系统“本地网络”权限".into();
    }
    if lower.contains("network is unreachable") || lower.contains("networkunreachable") {
        return "无法连接服务器：网络不可用".into();
    }
    if lower.contains("connection refused") || lower.contains("connectionrefused") {
        return "无法连接服务器：目标端口拒绝连接".into();
    }
    if lower.contains("permission denied") || lower.contains("permissiondenied") {
        return "无法连接服务器：网络访问被系统拒绝".into();
    }
    if lower.contains("failed to resolve")
        || lower.contains("resolveaddress")
        || lower.contains("no records found")
        || lower.contains("failed to lookup")
    {
        return "无法解析服务器地址".into();
    }
    if lower.contains("invalid server password") || lower.contains("invalidserverpassword") {
        return "服务器密码不正确".into();
    }
    if lower.contains("nickname is already in use") || lower.contains("nicknameinuse") {
        return "昵称已被占用".into();
    }
    if lower.contains("maxclients") || lower.contains("max clients") {
        return "服务器人数已满".into();
    }
    if lower.contains("banned") {
        return "无法加入：已被该服务器封禁".into();
    }
    if lower.contains("timed out")
        || lower.contains("timedout")
        || lower.contains("initservertimeout")
        || lower.contains("timeout while waiting")
    {
        return "连接超时，请检查地址与端口".into();
    }
    raw.to_owned()
}

fn publish_snapshot(con: &Connection, audio: &audio::Audio) {
    emit(json!({"type":"talkPermission","allowed":con.can_send_audio()}));
    if let Ok(s) = con.get_state() {
        let current = s
            .clients
            .get(&s.own_client)
            .map(|c| c.channel.0)
            .unwrap_or(0);
        if let Some(channel) = s.channels.get(&ChannelId(current)) {
            audio.codec.store(
                if channel.codec == Codec::OpusMusic {
                    1
                } else {
                    0
                },
                Ordering::Relaxed,
            );
        }
        let channels:Vec<_> = s.channels.values().map(|c|json!({"id":c.id.0,"parent":c.parent.0,"order":c.order.0,"name":c.name,"topic":c.topic,"locked":c.has_password.unwrap_or(false),"codec":format!("{:?}",c.codec)})).collect();
        let clients: Vec<_> = s
            .clients
            .values()
            .map(|c| {
                let uid = c.uid.as_ref().map(|u| {
                    let mut hex = String::with_capacity(u.0.len() * 2);
                    for byte in &u.0 {
                        use std::fmt::Write;
                        let _ = write!(&mut hex, "{byte:02x}");
                    }
                    hex
                });
                json!({"id":c.id.0,"uid":uid,"channel":c.channel.0,"name":c.name,"muted":c.input_muted,"deafened":c.output_muted})
            })
            .collect();
        emit(
            json!({"type":"snapshot","server":s.server.name,"welcome":s.server.welcome_message,"own":s.own_client.0,"currentChannel":current,"channels":channels,"clients":clients}),
        );
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn identity_roundtrip_keeps_security_level_and_key() {
        let id = Identity::create();
        let restored: Identity =
            serde_json::from_str(&serde_json::to_string(&id).unwrap()).unwrap();
        assert_eq!(restored.key().to_pub(), id.key().to_pub());
        assert_eq!(restored.level(), id.level());
    }
    #[test]
    fn command_utf8_validation_and_event_ownership() {
        assert!(serde_json::from_str::<Command>(
            r#"{"op":"audio","microphone":false,"deafened":true}"#
        )
        .is_ok());
        assert!(serde_json::from_str::<Command>(
            r#"{"op":"audio","microphone":true,"deafened":false,"vadEnabled":true,"vadThreshold":0.4,"noiseSuppression":true}"#
        )
        .is_ok());
        assert!(serde_json::from_str::<Command>(
            r#"{"op":"inputMonitor","enabled":true,"vadThreshold":0.35,"noiseSuppression":true}"#
        )
        .is_ok());
        assert!(
            serde_json::from_str::<Command>(r#"{"op":"playCue","cue":"pttOn","volume":0.9}"#)
                .is_ok()
        );
        assert!(serde_json::from_str::<Command>(r#"{"op":"listDevices"}"#).is_ok());
        assert!(serde_json::from_str::<Command>(
            r#"{"op":"audioDevices","input":"coreaudio:mic-1","output":null}"#
        )
        .is_ok());
        assert!(serde_json::from_str::<Command>(
            r#"{"op":"clientVolume","client":7,"volume":1.5}"#
        )
        .is_ok());
        assert!(serde_json::from_str::<Command>(
            r#"{"op":"privateChat","client":7,"text":"你好"}"#
        )
        .is_ok());
        assert!(
            serde_json::from_str::<Command>(r#"{"op":"poke","client":7,"text":"来开黑"}"#).is_ok()
        );
        emit(json!({"type":"test","text":"你好"}));
        let p = qs_poll();
        let text = unsafe { CStr::from_ptr(p).to_str().unwrap().to_owned() };
        assert!(text.contains("你好"));
        unsafe { qs_free_string(p) };
    }
    #[test]
    fn mute_sync_skips_redundant_updates_and_resets_on_reconnect() {
        let mut sync = MuteSync::default();
        assert_eq!(sync.pending_update(false, false), Some((true, false)));
        sync.mark_synced((true, false));
        // Volume-only adjustments with unchanged mute flags must not send client updates.
        assert_eq!(sync.pending_update(false, false), None);
        assert_eq!(sync.pending_update(true, false), Some((false, false)));
        sync.mark_synced((false, false));
        assert_eq!(sync.pending_update(true, false), None);
        sync.reset();
        assert_eq!(sync.pending_update(true, false), Some((false, false)));
    }
    #[test]
    fn friendly_error_maps_common_network_and_ts3_failures() {
        assert!(friendly_error_text(
            r#"Failed to connect to server at "x": [Connect(TsProto(Network(Os { code: 65, kind: HostUnreachable, message: "No route to host" })))]"#
        )
        .contains("本地网络"));
        assert!(
            friendly_error_text("Failed to resolve address: no records found").contains("解析")
        );
        assert!(
            friendly_error_text("Server refused connection: invalid server password")
                .contains("密码")
        );
        assert_eq!(friendly_error_text("连接超时"), "连接超时");
    }
    #[test]
    fn identity_ini_export_and_import_preserve_uid_and_level() {
        let original = Identity::create();
        let ini = export_identity_ini(&original);
        assert!(ini.contains("[Identity]"));
        let imported = parse_identity_input(&ini.replace('\n', "\r\n")).unwrap();
        assert_eq!(
            imported.key().to_pub().get_uid(),
            original.key().to_pub().get_uid()
        );
        assert_eq!(imported.level(), original.level());
        assert!(parse_identity_input("not a valid key").is_err());
    }
}
