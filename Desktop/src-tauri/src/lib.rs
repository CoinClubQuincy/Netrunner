//! NetRunner Desktop: the native core behind the Stella Chat, Multi-Terminal and Cyberdeck
//! Map web view. See ../../README.md for the architecture and security model.

mod commands;
mod endpoints;
mod secrets;
mod store;

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    tauri::Builder::default()
        .manage(commands::Streams::default())
        .setup(|app| {
            use tauri::Manager;
            if let Ok(dir) = app.path().app_data_dir() {
                secrets::init(dir.join("keyservice"));
            }
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            commands::app_info,
            commands::store_read,
            commands::store_write,
            commands::gateway_pair,
            commands::gateway_forget,
            commands::gateway_has_token,
            commands::gateway_models,
            commands::ollama_models,
            commands::chat_start,
            commands::chat_cancel,
            commands::arc_set_token,
            commands::arc_forget,
            commands::arc_has_token,
            commands::arc_get,
        ])
        .run(tauri::generate_context!())
        .expect("NetRunner Desktop failed to start");
}
