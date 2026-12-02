use moviebox_tui::{
    providers::{ReleaseProvider, models::*},
    service::MovieBoxService,
};
use serde_json::{Value, json};
use std::sync::OnceLock;
static RT: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
static SERVICE: OnceLock<MovieBoxService> = OnceLock::new();
async fn dispatch(v: Value) -> Result<Value, String> {
    let s = SERVICE.get_or_init(MovieBoxService::new);
    let p = ProviderKind::parse(v["provider"].as_str().unwrap_or("moviebox"))
        .ok_or("Unknown provider")?;
    let id = v["id"].as_str().unwrap_or("");
    let sn = v["season"].as_u64().unwrap_or(0) as usize;
    let ep = v["episode"].as_u64().unwrap_or(0) as usize;
    match v["op"].as_str().unwrap_or("") {
        "home" => Ok(json!(
            s.homepage("", v["page"].as_u64().unwrap_or(1) as usize)
                .await?
                .0
        )),
        "search" => Ok(json!(
            s.search_typed(
                p,
                v["query"].as_str().unwrap_or(""),
                v["page"].as_u64().unwrap_or(1) as usize
            )
            .await
            .map_err(|e| e.user_message(p))?
        )),
        "details" => Ok(json!(
            s.details_typed(p, id)
                .await
                .map_err(|e| e.user_message(p))?
        )),
        "releases" => {
            let r = match p {
                ProviderKind::MovieBox => s.client.episode_streams(id, sn, ep).await,
                ProviderKind::FourKHdHub => {
                    s.fourk_client
                        .as_ref()
                        .ok_or("Provider unavailable")?
                        .episode_streams(id, sn, ep)
                        .await
                }
                ProviderKind::Dramachi => {
                    ReleaseProvider::episode_streams(&s.dramachi_client, id, sn, ep).await
                }
                ProviderKind::BdixCircleFtp => s.circleftp_client.episode_streams(id, sn, ep).await,
                ProviderKind::BdixDhakaFlix => s.dhakaflix_client.episode_streams(id, sn, ep).await,
                _ => return Err("Select a native provider".into()),
            }
            .map_err(|e| e.user_message(p))?;
            Ok(json!(r))
        }
        "captions" => Ok(json!(
            s.get_ext_captions(id, v["resource_id"].as_str().unwrap_or(""), &[], sn, ep)
                .await?
        )),
        "resolve" => {
            let r: Release =
                serde_json::from_value(v["release"].clone()).map_err(|e| e.to_string())?;
            if r.provider == ProviderKind::FourKHdHub {
                let intent = if v["download"].as_bool().unwrap_or(false) {
                    ResolutionIntent::Download
                } else {
                    ResolutionIntent::Playback
                };
                return Ok(json!(
                    s.fourk_client
                        .as_ref()
                        .ok_or("Provider unavailable")?
                        .resolve_release(&r, intent)
                        .await
                        .map_err(|e| e.to_string())?
                ));
            }
            let m = r.mirrors.first().ok_or("No playable source available")?;
            Ok(json!(PlaybackSource {
                provider: r.provider,
                url: m.resolver_url.clone(),
                headers: m.headers.clone(),
                subtitle: None,
                source_label: m.label.clone(),
                max_height: None
            }))
        }
        "tv" => Ok(json!(
            moviebox_tui::providers::tv::parser::M3UParser::new()
                .fetch_playlist(v["url"].as_str().unwrap_or(""))
                .await
                .map_err(|e| e.to_string())?
        )),
        _ => Err("Unknown request".into()),
    }
}

use std::ffi::{CStr, CString, c_char};
#[unsafe(no_mangle)]
pub unsafe extern "C" fn moviebox_call(request: *const c_char) -> *mut c_char {
    let result = std::panic::catch_unwind(|| -> Result<Value,String> {
        if request.is_null() { return Err("Missing request".into()); }
        let text = unsafe { CStr::from_ptr(request) }.to_str().map_err(|e|e.to_string())?;
        let v = serde_json::from_str(text).map_err(|e|e.to_string())?;
        RT.get_or_init(||tokio::runtime::Runtime::new().expect("runtime")).block_on(async {
            tokio::time::timeout(std::time::Duration::from_secs(90),dispatch(v)).await
                .map_err(|_|"Request timed out. Please try again.".to_string())?
        })
    });
    let out = match result { Ok(Ok(data))=>json!({"data":data}), Ok(Err(e))=>json!({"error":e}), Err(_)=>json!({"error":"Engine request failed"}) };
    CString::new(out.to_string()).unwrap().into_raw()
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn moviebox_free(value: *mut c_char) {
    if !value.is_null() { drop(unsafe {CString::from_raw(value)}); }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test] fn invalid_request_is_json_and_can_be_freed() {
        let request=CString::new("{\"op\":\"unsupported\",\"provider\":\"unknown\"}").unwrap();
        unsafe {
            let ptr=moviebox_call(request.as_ptr());
            let value:Value=serde_json::from_str(CStr::from_ptr(ptr).to_str().unwrap()).unwrap();
            assert!(value["error"].is_string());
            moviebox_free(ptr);
        }
    }
}

