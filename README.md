# 3MF Metadata Fixer

一个 Windows PowerShell 工具，用于批量整理 3MF 文件的模型元数据。它将 `Title` 改为文件名（不含 `.3mf` 后缀），并移除 `DesignModelId`。文件名里的 `&` 等特殊字符会按 XML 规则转义，读取标题时仍显示原字符。

## 使用方法

1. 将 `fix-3mf.bat` 和 `fix-3mf.ps1` 放到要处理的 `.3mf` 文件所在的文件夹。
2. 双击 `fix-3mf.bat`。选择「是」启动托盘监控，选择「否」手动扫描一次。
3. 使用托盘监控时，可以右键点击托盘图标并选择「退出」。

也可以在 Windows PowerShell 中执行一次批处理，并在终端查看统计结果：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\fix-3mf.ps1 -Batch
```

## 处理范围

- 只扫描脚本所在的文件夹。子文件夹和 `*.bak.3mf` 文件会被跳过。
- 脚本使用固定的修改时间下限，跳过本地时间 2026 年 6 月 27 日零点及以前修改的文件。
- 脚本处理压缩包中 `3D/3dmodel.model` 里的已有标题。需要修改时会覆盖原 3MF 文件，建议先备份重要文件。
- 运行时生成的 `.processed.json` 用于缓存处理记录，`fix-3mf.log` 用于记录运行日志。

## 许可证

[MIT](LICENSE)
