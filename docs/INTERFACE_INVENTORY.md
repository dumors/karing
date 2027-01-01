# 接口清单（阶段 0 冻结）

生成日期 2027-01-01。68 个缺失文件 + vpn_service 本地包。签名以调用点反推为准，实施文件即接口定义；本表记录引用规模与状态。

核实结论：Flutter 3.50.3 / Dart 3.14.3 本地工具链满足 pubspec（flutter>=3.50.0, sdk>=3.12.2）；KaringX git override 依赖（app_installer/flutter_inappwebview/webdav_client/android_package_manager/move_to_background/screen_capturer）全部公开可拉，flutter pub get 成功（281 依赖）。vpn_service 改为仓库内 packages/vpn_service 本地包。官方 sing-box 核心先行，魔改冷门协议明确报错。

| 文件 | 引用文件数 | 状态 |
|---|---|---|
| lib/app/local_services/vpn_service.dart | 23 | 补齐中（阶段1/2 Dart层） |
| lib/app/private/app_url_utils_private.dart | 3 | 补齐中（阶段1/2 Dart层） |
| lib/app/private/sentry_utils_private.dart | 1 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/accessibility_utils.dart | 8 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/app_args.dart | 1 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/app_lifecycle_state_notify.dart | 11 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/app_scheme_actions.dart | 5 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/app_utils.dart | 18 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/assets_utils.dart | 1 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/auto_conf_utils.dart | 4 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/auto_update_utils.dart | 2 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/backup_and_sync_utils.dart | 5 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/clash_api.dart | 6 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/cloudflare_warp_api.dart | 2 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/convert_utils.dart | 5 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/crypto_utils.dart | 1 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/device_utils.dart | 3 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/did.dart | 4 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/diversion_custom_utils.dart | 3 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/download_utils.dart | 1 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/emoji_utils.dart | 1 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/error_reporter_utils.dart | 3 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/file_utils.dart | 24 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/geoip_subnet_utils.dart | 1 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/http_overrides_utils.dart | 1 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/http_utils.dart | 10 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/icloud_utils.dart | 1 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/icon_utils.dart | 1 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/install_referrer_utils.dart | 4 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/karing_utils.dart | 1 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/local_notifications_utils.dart | 1 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/local_storage.dart | 2 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/log.dart | 31 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/main_channel_utils.dart | 2 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/move_to_background_utils.dart | 2 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/network_utils.dart | 11 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/notice_utils.dart | 2 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/package_manager_android.dart | 6 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/parallel_task_queue.dart | 2 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/path_utils.dart | 30 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/platform_utils.dart | 28 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/process_utils_macos.dart | 2 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/proxy_conf_utils.dart | 34 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/qrcode_utils.dart | 4 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/ruleset_codes_utils.dart | 3 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/sentry_utils.dart | 4 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/share_utils.dart | 4 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/singbox_config_builder.dart | 18 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/singbox_dns.dart | 2 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/singbox_json_utils.dart | 1 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/singbox_outbound.dart | 4 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/single_instance_utils.dart | 1 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/stacktrace_utils.dart | 2 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/system_scheme_utils.dart | 6 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/system_utils.dart | 1 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/tag_gen.dart | 2 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/uri_utils.dart | 2 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/url_launcher_utils.dart | 10 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/uwp_utils.dart | 1 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/version_compare_utils.dart | 3 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/vpn_action_handler.dart | 3 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/webdav_client_utils.dart | 1 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/websocket.dart | 3 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/window_message_utils.dart | 1 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/window_utils.dart | 4 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/windows_tun_fix_utils.dart | 1 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/windows_version_helper.dart | 1 | 补齐中（阶段1/2 Dart层） |
| lib/app/utils/zip_utils.dart | 2 | 补齐中（阶段1/2 Dart层） |
| packages/vpn_service (vpn_service/state/proxy_manager) | 17 | Dart骨架，未实现原生明确报错 |
