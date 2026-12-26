use std::{
    fs, io,
    sync::{mpsc, Arc, Mutex},
    time::{Duration, Instant},
};

use hbb_common::{
    config::{self, Config, Socks5Server},
    proxy::{Proxy, ProxyScheme},
    sha2::{Digest, Sha256},
    sodiumoxide::crypto::sign,
    tokio::{
        self,
        sync::{oneshot, watch},
        time::sleep,
    },
    ResultType,
};
use serde::Deserialize;
use serde_json::{json, Value};
use uuid::Uuid;

const POLL_RETRY: Duration = Duration::from_secs(3);
const POLL_TIMEOUT: Duration = Duration::from_secs(30);
const RESULT_TIMEOUT: Duration = Duration::from_secs(12);
const MAX_REQUEST_WINDOW: Duration = Duration::from_secs(35);
const SESSION_IDLE_TIMEOUT: Duration = Duration::from_secs(120);
const ENABLED_DEPLOYMENT: &str = "computer-use-deployment";

static WINDOW_WORKER: Mutex<Option<watch::Sender<bool>>> = Mutex::new(None);
#[cfg(feature = "flutter")]
static MAIN_WINDOW_ELIGIBLE: std::sync::atomic::AtomicBool =
    std::sync::atomic::AtomicBool::new(false);

fn allowed_api(api: &str) -> bool {
    let (Ok(url), Ok(public)) = (
        reqwest::Url::parse(api),
        reqwest::Url::parse(crate::common::PUBLIC_API_SERVER),
    ) else {
        return false;
    };
    matches!(url.scheme(), "http" | "https")
        && url
            .host_str()
            .is_some_and(|host| Some(host.trim_end_matches('.')) != public.host_str())
        && url.username().is_empty()
        && url.password().is_none()
        && url.query().is_none()
        && url.fragment().is_none()
}

pub(crate) fn set_enabled(enabled: bool) -> io::Result<()> {
    let path = Config::path(ENABLED_DEPLOYMENT);
    if !enabled {
        return match fs::remove_file(path) {
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
            result => result,
        };
    }
    let (api, deployment) = super::account_login_context();
    if !allowed_api(&api) {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "Remote Computer Use requires a self-hosted HTTP or HTTPS API.",
        ));
    }
    let parent = path
        .parent()
        .filter(|path| !path.as_os_str().is_empty())
        .ok_or_else(|| {
            io::Error::new(
                io::ErrorKind::NotFound,
                "User configuration directory unavailable.",
            )
        })?;
    fs::create_dir_all(parent)?;
    fs::write(path, deployment)
}

fn enabled_deployment() -> Option<String> {
    fs::read_to_string(Config::path(ENABLED_DEPLOYMENT))
        .ok()
        .filter(|value| !value.is_empty())
}

#[derive(PartialEq)]
struct Binding {
    api: String,
    deployment: String,
    token: String,
    id: String,
    uuid: String,
    proxy: Option<Socks5Server>,
}

impl Binding {
    async fn current() -> Option<Self> {
        let enabled = enabled_deployment()?;
        #[cfg(windows)]
        let id = crate::ipc::get_config_async("id", 1000)
            .await
            .ok()
            .flatten()
            .filter(|id| !id.is_empty())
            .unwrap_or_else(Config::get_id);
        #[cfg(not(windows))]
        let id = Config::get_id();
        let options = super::account_options_async().await;
        let (api, _, _, deployment) = super::account_deployment(&options);
        if enabled != deployment
            || !allowed_api(&api)
            || config::option2bool(
                "stop-service",
                options.get("stop-service").map_or("", String::as_str),
            )
        {
            return None;
        }
        let proxy = crate::ipc::get_socks_async(1000).await;
        let [token, binding] = super::confirmed_account_options()?;
        let token = super::bound_account_token(token, binding, &deployment);
        if token.is_empty()
            || id.is_empty()
            || enabled_deployment().as_deref() != Some(deployment.as_str())
        {
            return None;
        }
        Some(Self {
            api,
            deployment,
            token,
            id,
            uuid: crate::encode64(hbb_common::get_uuid()),
            proxy,
        })
    }

    async fn post(
        &self,
        client: &reqwest::Client,
        key: &sign::SecretKey,
        operation: &str,
        body: &str,
        timeout: Duration,
    ) -> ResultType<reqwest::Response> {
        let timestamp = (hbb_common::get_time() / 1000).to_string();
        let message = format!(
            "capylink-computer-use-v1\n{operation}\n{timestamp}\n{:x}\n{:x}",
            Sha256::digest(self.token.as_bytes()),
            Sha256::digest(body.as_bytes())
        );
        let signature = sign::sign_detached(message.as_bytes(), key);
        Ok(client
            .post(format!(
                "{}/api/computer-use/{operation}",
                self.api.trim_end_matches('/')
            ))
            .bearer_auth(&self.token)
            .header("X-Computer-Use-Time", timestamp)
            .header(
                "X-Computer-Use-Signature",
                crate::encode64(signature.to_bytes()),
            )
            .header("Content-Type", "application/json")
            .body(body.to_owned())
            .timeout(timeout)
            .send()
            .await?)
    }
}

#[derive(Deserialize)]
struct Delivery {
    request_id: String,
    caller_session: String,
    deadline_from_poll_start_ms: u64,
    request: Value,
}

impl Delivery {
    fn deadline(&self, poll_started: Instant) -> Instant {
        // The server measures from its receipt of this poll. Starting the same
        // interval before sending makes the deadline conservative on both legs.
        poll_started
            + Duration::from_millis(self.deadline_from_poll_start_ms)
                .min(POLL_TIMEOUT + MAX_REQUEST_WINDOW)
    }
}

struct DesktopWork {
    caller_session: String,
    deadline: Instant,
    request: Value,
    result: oneshot::Sender<Option<Value>>,
}

#[derive(Default)]
struct CompletedRequest {
    id: String,
    body: String,
}

impl CompletedRequest {
    async fn execute_once(
        &mut self,
        delivery: Delivery,
        deadline: Instant,
        executor: &mpsc::Sender<DesktopWork>,
        poll_body: &Value,
    ) -> ResultType<()> {
        if self.id == delivery.request_id && !self.body.is_empty() {
            return Ok(());
        }
        let (result, receive) = oneshot::channel();
        executor
            .send(DesktopWork {
                caller_session: delivery.caller_session,
                deadline,
                request: delivery.request,
                result,
            })
            .map_err(|_| hbb_common::anyhow::anyhow!("desktop executor stopped"))?;
        let mut body = poll_body.clone();
        body["request_id"] = json!(delivery.request_id);
        body["response"] = receive.await?.unwrap_or(Value::Null);
        *self = Self {
            id: delivery.request_id,
            body: body.to_string(),
        };
        Ok(())
    }
}

impl DesktopWork {
    fn fail(self, message: String) {
        let response = self.request.get("id").map(|id| {
            json!({
                "jsonrpc": "2.0", "id": id, "error": {"code": -32000, "message": message},
            })
        });
        let _ = self.result.send(response);
    }
}

fn desktop_executor(
    deployment: String,
    active: watch::Receiver<bool>,
    worker_lock: Arc<fs::File>,
) -> std::io::Result<mpsc::Sender<DesktopWork>> {
    let (send, receive) = mpsc::channel::<DesktopWork>();
    std::thread::Builder::new()
        .name("computer-use-desktop".into())
        .spawn(move || {
            // Retain exclusivity through cleanup, even after the network task is canceled.
            let _worker_lock = worker_lock;
            let mut caller_session = String::new();
            let mut session = crate::computer_use::RemoteSession::default();
            loop {
                let work = match receive.recv_timeout(SESSION_IDLE_TIMEOUT) {
                    Ok(work) => work,
                    Err(mpsc::RecvTimeoutError::Timeout) => {
                        if let Err(error) = session.end() {
                            hbb_common::log::trace!("Computer Use idle session close: {error}");
                        }
                        caller_session.clear();
                        continue;
                    }
                    Err(mpsc::RecvTimeoutError::Disconnected) => break,
                };
                if Instant::now() >= work.deadline {
                    work.fail("Computer Use request expired before dispatch.".into());
                    continue;
                }
                let switching =
                    caller_session != work.caller_session || work.request["method"] == "initialize";
                if switching {
                    let closed = session.end();
                    session = crate::computer_use::RemoteSession::default();
                    caller_session.clear();
                    if let Err(error) = closed {
                        work.fail(error);
                        continue;
                    }
                }
                let enabled = enabled_deployment().as_deref() == Some(deployment.as_str());
                if !*active.borrow() {
                    work.fail("The main window closed before Computer Use dispatch.".into());
                    continue;
                }
                if !enabled {
                    work.fail("Remote Computer Use was disabled before dispatch.".into());
                    continue;
                }
                if Instant::now() >= work.deadline {
                    work.fail("Computer Use request expired before dispatch.".into());
                    continue;
                }
                if switching {
                    caller_session = work.caller_session;
                }
                let result = crate::computer_use::handle_remote_request(&mut session, work.request);
                if work.result.send(result).is_err() {
                    break;
                }
            }
            if let Err(error) = session.end() {
                hbb_common::log::trace!("Computer Use session close: {error}");
            }
        })?;
    Ok(send)
}

pub(crate) fn main_window_startup() {
    #[cfg(windows)]
    if !matches!(crate::platform::windows::is_elevated(None), Ok(false)) {
        return;
    }
    #[cfg(feature = "flutter")]
    MAIN_WINDOW_ELIGIBLE.store(true, std::sync::atomic::Ordering::Release);
    #[cfg(not(feature = "flutter"))]
    set_main_window_active(true);
}

#[cfg(feature = "flutter")]
#[no_mangle]
pub extern "C" fn capylink_computer_use_main_window_active(active: bool) {
    if MAIN_WINDOW_ELIGIBLE.load(std::sync::atomic::Ordering::Acquire) {
        set_main_window_active(active);
    }
}

fn set_main_window_active(active: bool) {
    let mut worker = WINDOW_WORKER.lock().unwrap();
    if !active {
        if let Some(worker) = worker.take() {
            worker.send_replace(false);
        }
        return;
    }
    if worker.as_ref().is_some_and(|worker| !worker.is_closed()) || enabled_deployment().is_none() {
        return;
    }
    let (active, updates) = watch::channel(true);
    match std::thread::Builder::new()
        .name("computer-use-network".into())
        .spawn(move || run(updates))
    {
        Ok(_) => *worker = Some(active),
        Err(error) => hbb_common::log::error!("Could not start Computer Use worker: {error}"),
    }
}

fn try_worker_lock(path: &std::path::Path) -> io::Result<Option<fs::File>> {
    #[cfg(unix)]
    use std::os::unix::fs::OpenOptionsExt;

    let mut options = fs::OpenOptions::new();
    options.read(true).write(true).create(true).truncate(false);
    #[cfg(unix)]
    options.mode(0o600);
    let file = options.open(path)?;
    #[cfg(unix)]
    {
        use hbb_common::libc;
        use std::os::fd::AsRawFd;
        if unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } != 0 {
            let error = io::Error::last_os_error();
            if error.kind() == io::ErrorKind::WouldBlock {
                return Ok(None);
            }
            return Err(error);
        }
    }
    #[cfg(windows)]
    {
        use std::os::windows::io::AsRawHandle;
        use windows::Win32::{
            Foundation::{ERROR_LOCK_VIOLATION, HANDLE},
            Storage::FileSystem::LockFile,
        };
        if let Err(error) = unsafe { LockFile(HANDLE(file.as_raw_handle()), 0, 0, 1, 0) } {
            if error.code() == ERROR_LOCK_VIOLATION.to_hresult() {
                return Ok(None);
            }
            return Err(io::Error::other(error));
        }
    }
    Ok(Some(file))
}

fn strict_client(config: Option<&Socks5Server>) -> ResultType<reqwest::Client> {
    let mut builder = reqwest::Client::builder()
        .no_proxy()
        .use_rustls_tls()
        .redirect(reqwest::redirect::Policy::none());
    if let Some(config) = config {
        let proxy = Proxy::from_conf(config, None)?;
        let url = match &proxy.intercept {
            ProxyScheme::Http { host, .. } => format!("http://{host}"),
            ProxyScheme::Https { host, .. } => format!("https://{host}"),
            ProxyScheme::Socks5 { addr, .. } => format!("socks5://{addr}"),
        };
        let mut configured = reqwest::Proxy::all(url)?;
        if let Some(auth) = proxy.intercept.maybe_auth() {
            if !auth.username().is_empty() && !auth.password().is_empty() {
                configured = configured.basic_auth(auth.username(), auth.password());
            }
        }
        builder = builder.proxy(configured);
    }
    Ok(builder.build()?)
}

#[tokio::main(flavor = "current_thread")]
async fn run(mut active: watch::Receiver<bool>) {
    let desktop_active = active.clone();
    tokio::select! {
        biased;
        _ = active.changed() => {},
        _ = run_while_active(desktop_active) => {},
    }
}

async fn run_while_active(active: watch::Receiver<bool>) {
    let lock_path = Config::path("computer-use-worker.lock");
    let worker_lock = loop {
        match try_worker_lock(&lock_path) {
            Ok(Some(file)) => break Arc::new(file),
            Ok(None) => sleep(POLL_RETRY).await,
            Err(error) => {
                hbb_common::log::trace!("Could not lock Computer Use worker: {error}");
                return;
            }
        }
    };
    loop {
        if let Some(binding) = Binding::current().await {
            if let Some(key) = sign::SecretKey::from_slice(&Config::get_key_pair().0) {
                let result = match strict_client(binding.proxy.as_ref()) {
                    Ok(client) => {
                        run_binding(&client, &binding, &key, active.clone(), worker_lock.clone())
                            .await
                    }
                    Err(error) => Err(error),
                };
                if let Err(error) = result {
                    hbb_common::throttled_log!(
                        crate::common::API_LOG_INTERVAL,
                        warn,
                        "Computer Use worker stopped: {error}"
                    );
                } else {
                    while Binding::current().await.as_ref() == Some(&binding) {
                        sleep(POLL_RETRY).await;
                    }
                }
            }
        }
        sleep(POLL_RETRY).await;
    }
}

async fn run_binding(
    client: &reqwest::Client,
    binding: &Binding,
    key: &sign::SecretKey,
    active: watch::Receiver<bool>,
    worker_lock: Arc<fs::File>,
) -> ResultType<()> {
    let worker_id = Uuid::new_v4();
    let poll_body = json!({
        "device_id": binding.id, "device_uuid": binding.uuid, "worker_id": worker_id.to_string(),
    });
    let poll_json = poll_body.to_string();
    let executor = desktop_executor(binding.deployment.clone(), active, worker_lock)?;
    // The API queues one request per device and pins a delivery to this worker.
    // A different ID cannot be followed by a retry of the preceding request.
    let mut completed = CompletedRequest::default();
    while Binding::current().await.as_ref() == Some(binding) {
        let poll_started = Instant::now();
        let response = binding
            .post(client, key, "poll", &poll_json, POLL_TIMEOUT)
            .await;
        let delivery = match response {
            Ok(response) if response.status() == reqwest::StatusCode::NO_CONTENT => {
                sleep(POLL_RETRY).await;
                continue;
            }
            Ok(response)
                if matches!(
                    response.status(),
                    reqwest::StatusCode::UNAUTHORIZED
                        | reqwest::StatusCode::FORBIDDEN
                        | reqwest::StatusCode::NOT_FOUND
                ) =>
            {
                hbb_common::log::trace!(
                    "Computer Use polling disabled for this binding: {}",
                    response.status()
                );
                return Ok(());
            }
            Ok(response) if response.status().is_success() => response.json::<Delivery>().await?,
            other => {
                let error = match other {
                    Ok(response) => response.status().to_string(),
                    Err(error) => error.to_string(),
                };
                hbb_common::throttled_log!(
                    crate::common::API_LOG_INTERVAL,
                    warn,
                    "Computer Use poll failed: {error}"
                );
                sleep(POLL_RETRY).await;
                continue;
            }
        };
        let deadline = delivery.deadline(poll_started);
        if Binding::current().await.as_ref() != Some(binding) {
            return Ok(());
        }
        if Instant::now() >= deadline {
            sleep(POLL_RETRY).await;
            continue;
        }
        completed
            .execute_once(delivery, deadline, &executor, &poll_body)
            .await?;
        while Binding::current().await.as_ref() == Some(binding) {
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                break;
            }
            match binding
                .post(
                    client,
                    key,
                    "result",
                    &completed.body,
                    RESULT_TIMEOUT.min(remaining),
                )
                .await
            {
                Ok(response) if response.status().is_success() => break,
                Ok(response) if response.status().is_client_error() => {
                    if response.status() != reqwest::StatusCode::GONE
                        && Binding::current().await.as_ref() == Some(binding)
                    {
                        let remaining = deadline.saturating_duration_since(Instant::now());
                        if remaining.is_zero() {
                            break;
                        }
                        let mut cancel_body = poll_body.clone();
                        cancel_body["request_id"] = json!(completed.id);
                        let cancel = binding
                            .post(
                                client,
                                key,
                                "cancel",
                                &cancel_body.to_string(),
                                RESULT_TIMEOUT.min(remaining),
                            )
                            .await;
                        if let Err(error) =
                            cancel.and_then(|res| res.error_for_status().map_err(Into::into))
                        {
                            hbb_common::log::trace!("Computer Use cancellation failed: {error}");
                        }
                    }
                    hbb_common::bail!("result rejected with HTTP {}", response.status());
                }
                Ok(response) => hbb_common::log::trace!(
                    "Computer Use result returned HTTP {}",
                    response.status()
                ),
                Err(error) => hbb_common::log::trace!("Computer Use result upload failed: {error}"),
            }
            sleep(POLL_RETRY.min(deadline.saturating_duration_since(Instant::now()))).await;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn delayed_poll_response_does_not_extend_dispatch_deadline() {
        let started = Instant::now();
        let received = started + Duration::from_secs(12);
        let delivery: Delivery = serde_json::from_value(json!({
            "request_id": "request",
            "caller_session": "caller",
            "deadline_from_poll_start_ms": 10_000,
            "request": {"jsonrpc": "2.0", "id": 1, "method": "ping"},
        }))
        .unwrap();
        assert!(delivery.deadline(started) < received);
    }

    #[test]
    fn rejects_equivalent_public_api_urls() {
        let public = reqwest::Url::parse(crate::common::PUBLIC_API_SERVER).unwrap();
        let host = public.host_str().unwrap();
        assert!(!allowed_api(public.as_str()));
        assert!(!allowed_api(&format!(
            "https://{}:443/",
            host.to_uppercase()
        )));
        assert!(!allowed_api(&format!("https://{host}.:8443/path")));
        assert!(!allowed_api(&format!("http://{host}")));
        assert!(!allowed_api("ftp://computer-use.example.net"));
        assert!(allowed_api("http://192.168.1.2:21114"));
        assert!(allowed_api("https://computer-use.example.net:443"));
    }

    #[tokio::test]
    async fn desktop_rejects_work_past_the_delivery_deadline() {
        let (_active, receiver) = watch::channel(true);
        let file = fs::File::open(std::env::current_exe().unwrap()).unwrap();
        let executor = desktop_executor(String::new(), receiver, Arc::new(file)).unwrap();
        let (result, receive) = oneshot::channel();
        executor
            .send(DesktopWork {
                caller_session: "caller".into(),
                deadline: Instant::now(),
                request: json!({"jsonrpc": "2.0", "id": 1, "method": "ping"}),
                result,
            })
            .unwrap();
        let response = receive.await.unwrap().unwrap();
        assert_eq!(response["id"], 1);
        assert_eq!(
            response["error"]["message"],
            "Computer Use request expired before dispatch."
        );
    }

    #[tokio::test]
    async fn desktop_rejects_work_after_main_window_closes() {
        let (active, receiver) = watch::channel(true);
        let file = fs::File::open(std::env::current_exe().unwrap()).unwrap();
        let executor = desktop_executor(String::new(), receiver, Arc::new(file)).unwrap();
        active.send_replace(false);
        let (result, receive) = oneshot::channel();
        executor
            .send(DesktopWork {
                caller_session: "caller".into(),
                deadline: Instant::now() + Duration::from_secs(10),
                request: json!({"jsonrpc": "2.0", "id": 1, "method": "ping"}),
                result,
            })
            .unwrap();
        let response = receive.await.unwrap().unwrap();
        assert_eq!(response["id"], 1);
        assert_eq!(
            response["error"]["message"],
            "The main window closed before Computer Use dispatch."
        );
    }

    #[cfg(target_os = "linux")]
    #[test]
    fn worker_lock_is_exclusive_until_released() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("worker.lock");
        let first = try_worker_lock(&path).unwrap().unwrap();
        assert!(try_worker_lock(&path).unwrap().is_none());
        drop(first);
        assert!(try_worker_lock(&path).unwrap().is_some());
    }

    #[tokio::test]
    async fn retried_delivery_reuses_the_first_result() {
        let (executor, queue) = mpsc::channel::<DesktopWork>();
        let desktop = std::thread::spawn(move || {
            let mut dispatches = 0;
            for work in queue {
                dispatches += 1;
                work.result
                    .send(Some(json!({"count": dispatches})))
                    .unwrap();
            }
            dispatches
        });
        let mut completed = CompletedRequest::default();
        let poll_body = json!({"worker_id": "worker"});
        for _ in 0..2 {
            let delivery = Delivery {
                request_id: "retried".into(),
                caller_session: "caller".into(),
                deadline_from_poll_start_ms: 1_000,
                request: json!({"id": 1, "method": "click"}),
            };
            completed
                .execute_once(delivery, Instant::now(), &executor, &poll_body)
                .await
                .unwrap();
            let body: Value = serde_json::from_str(&completed.body).unwrap();
            assert_eq!(body["request_id"], "retried");
            assert_eq!(body["response"]["count"], 1);
        }
        drop(executor);
        assert_eq!(desktop.join().unwrap(), 1);
    }
}
