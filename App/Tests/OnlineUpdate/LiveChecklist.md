# XTools 在线升级权限继承与发布验收清单（UP-11）

1. **三版预发公证包 A → B → C 连续在线升级**：
   - 使用同一正式 Developer ID Team、`com.dockerun.xtools` Bundle ID、Universal 2（arm64 + x86_64）与 Apple 公证。
   - A 由用户首次授予辅助功能、屏幕录制与 Finder 扩展权限，随后通过 HTTPS + Sparkle 连续自动升级至 B 与 C。
2. **环境矩阵**：
   - Apple Silicon + Intel；
   - macOS 14.x（最低支持版本）+ 当前最新 macOS；
   - `~/Applications`（普通用户）+ `/Applications`（管理员授权路径）。
3. **每次升级后核对**：
   - 运行 `Scripts/access-status.sh <实际.app>`，确认主包/扩展路径与版本；
   - 实测触控板手势、屏幕录制/截图、Finder 扩展、**风扇控制提权**与**窗口汇聚跨桌面**（验证 Hardened Runtime 兼容）；
   - 确认 A→B 与 B→C 均为 0 次重新授权。
