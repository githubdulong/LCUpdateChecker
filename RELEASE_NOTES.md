## LCUpdateChecker 0.9.26

1、修复源版本低于包内版本（如 Filza）时检测不到更新，版本判定全面合理化
2、修复源版本滞后时可能误报更新、相等版本日志误导

1. Fixed updates not being detected when the source version is lower than the in-package version (e.g. Filza); version detection is now fully rationalized
2. Fixed possible false update prompts when the source lags behind, and misleading logs for equal versions
