## LCUpdateChecker 0.9.23

### 完善备份细节

- **SideStore+LiveContainer 全量备份 / 恢复 / 校验**：已安装 App 与数据、插件、设置、缓存、钥匙串与 SideStore 账户一并备份为单个 ZIP 压缩包；恢复时直接选压缩包流式解压，校验时直接读包内目录与校验和、不解压落地；删除 LiveContainer 重装后也可凭备份恢复。
- **备份位置自选**：本机「文件」、iCloud、外置存储均可；已有备份时可覆盖、保留两者或取消，与 iOS「文件」App 逻辑一致；校验只针对所选位置里最新的那个备份包。
- **排除项**：可排除缓存、tmp 或指定 App（列表显示真实 App 图标与大小），默认全量备份不排除；钥匙串、SideStore 账户与设置永不排除，被排除内容恢复时不会被删除。
- **WebDAV**：可配置 WebDAV 服务器，备份包流式上传、远程列包恢复、只校验远程最新包；密码存钥匙串，不落明文。SMB 可经 iOS「文件」App 连接服务器后选为备份位置。
- **后台续备**：备份可切后台继续，进程被挂起或杀掉后重开自动续备，完成或失败发通知，不用一直停在页面等。
- **单文件失败不作废整份**：单个文件多法重试仍读不了时跳过继续，跳过清单写入备份并在完成时明示；含跳过清单的备份仍可校验与恢复。
- 只有 LiveContainer（无 SideStore）时备份照常，入口与包名自适应显示「LiveContainer 备份」；有 SideStore 才显示「SideStore+LiveContainer 备份」。
- 备份功能**默认未启用**。

### 其他

- **一键更新**：多个 App 需要更新时，一键顺序下载、排队交 LiveContainer 逐个安装，单个失败跳过继续，最后汇总，可取消。

---

### Improved backup details

- **Full SideStore+LiveContainer backup / restore / verify**: installed apps and data, tweaks, settings, caches, keychain and the SideStore account are backed up into a single ZIP archive; restore streams directly from the archive, verify reads the archive directory and checksums without extracting; a backup can restore everything after deleting and reinstalling LiveContainer.
- **Choose where backups live**: on-device Files, iCloud or external storage; overwrite, keep both, or cancel like the iOS Files app; verification targets only the newest backup at the chosen location.
- **Exclusions**: optionally exclude caches, tmp, or specific apps (listed with real app icons and sizes); full backup by default; keychain, SideStore account and settings are never excluded, and excluded content is preserved on restore.
- **WebDAV**: stream backups to a WebDAV server, restore from a remote listing, verify only the newest remote backup; the password stays in the keychain. SMB works by connecting the server in the iOS Files app and picking it as the backup location.
- **Background resume**: backups continue in the background and resume automatically after the process is suspended or killed, with a notification when done or failed.
- **One bad file never voids the backup**: files that still cannot be read after several methods are skipped and listed in the backup; such backups still verify and restore.
- With LiveContainer only (no SideStore), backup still works and is labeled “LiveContainer Backup”; “SideStore+LiveContainer Backup” appears only when SideStore is present.
- Backup is **disabled by default**.

### Also in this release

- **Update all**: when several apps need updates, download them one by one and hand them to LiveContainer in order for installation; failures are skipped and summarized, and the queue can be cancelled.
