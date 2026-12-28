# Spark 聊天插件

使用支持 `messages` 的本地版 Spark。解压插件，输入 `cfg`，在 Plugins 选择 Install，选中 .launcherplugin 目录，再勾选启用。取消勾选即可停用，Uninstall 移入废纸篓。两个插件都无需后台服务。它们不参与 `ss` 搜索。

## 微信

在 Mac 上启动微信并打开要回复的聊天。允许 Spark 使用系统辅助功能。输入 `wx` 或 `微信`，也可以用 `wx 名字` 筛选。当前聊天排在前面。只列出微信辅助功能可读取的近期会话。其他会话仅显示列表摘要。插件不会启动已退出的微信。普通预览不会主动切换聊天。

### 隐藏微信

可以用 ⌘H 隐藏微信，保持聊天窗口已打开且未最小化。微信隐藏时不提供实时聊天窗口。Spark 仅在内存里保留最后一次成功预览的一个聊天，最多 10 条，保留 15 分钟。界面显示上次预览时间。不同微信进程不复用预览。

- 输入 `wx` 查看上次预览、选择、复制或写回复，不会显示微信。
- 没有预览时按回车，或按 ⇧⌘R 主动刷新。微信会短暂出现，读取当前聊天后自动再次隐藏。
- 回车或 ⌘R 写回复，⌘回车提交。提交时微信也会短暂出现。发送前会重新检查微信进程、唯一的聊天标题、草稿和输入焦点。当前会话不符会取消发送。成功或失败都会尝试重新隐藏。未确认发送结果时请先核对消息，避免重复发送。
- 需要持续查看微信时按 ⌘O。此操作会让微信留在前台。

### 常用操作

- ↑↓ 选择会话，Tab 选择最新消息，↑↓ 切换消息，Shift 加方向键多选，⌘C 复制，Tab 或 Esc 返回。
- ⌘O 主动还原已经运行的微信并打开选中的聊天。会话切换可能标为已读。重名或无法核对目标时会中止。写回复时按 ⌘O 会在内存中暂存一份草稿，回来后在同一会话按回车继续编辑。退出 Spark 后清空。
- 窗口可见并且系统已允许屏幕读取时，插件用 ScreenCaptureKit 仅采样微信消息区左右各 58 点的头像区域。图像只在内存中处理，不保存或上传。根据两侧的图像变化估计原始左右位置，无法识别时居中。最小化或没有屏幕权限时仍可预览可读取的文字。
- 预览区底部有固定回复按钮。回车或 ⌘R 在 Spark 写文字，回车换行，⌘回车提交，Esc 取消。限 2000 个 UTF-16 编码单元。
- 同名、会话变更、焦点不符或微信已有草稿时不发送。插件通过辅助功能写入并核对输入框，向微信进程发送一次回车。依赖微信的回车发送设置。未确认时请先检查微信，避免重复发送。出现聊天气泡不代表对方已收到。
- 微信版本变化可能影响可见信息。最多预览十条可读取的消息气泡。插件不直接访问聊天数据库，也不保存消息历史。复制的内容进入系统剪贴板及正常剪贴板历史。

## Teams

输入 `tm`，回车进行登录。需要组织允许的 Microsoft Entra 公共客户端、设备代码登录及 Microsoft Graph 委托权限 Chat.Read。单租户填写 `租户 GUID / 客户端 GUID`，多租户可只填客户端 GUID。仅在 Microsoft 页面登录。不要填写密码或密钥。

`tm 名字` 筛选 Graph 返回的首批最多 50 个近期会话，可预览最近十条记录中的文本，回车打开 Teams 链接。Teams 插件没有发送权限。仅将短期访问令牌放入本机钥匙串，过期重新登录。停用或卸载前输入 `tm /logout` 并回车删除本地凭据。

[设备代码登录](https://learn.microsoft.com/en-us/entra/identity-platform/v2-oauth2-device-code) · [列出聊天](https://learn.microsoft.com/en-us/graph/api/chat-list?view=graph-rest-1.0) · [读取消息](https://learn.microsoft.com/en-us/graph/api/chat-list-messages?view=graph-rest-1.0)

## 构建

在项目根目录使用 `plugins/messages/build.sh wechat` 或 `plugins/messages/build.sh teams`。默认输出到 build/messages。可传入 SIGN_ID 指定本机签名身份。支持 macOS 14 及以上的 Apple Silicon 和 Intel 构建。开发签名版本未公证。

离线验证 Teams 格式转换可将 `plugins/teams/main.swift` 和 `plugins/teams/Fixtures.swift.txt` 按顺序拼接到临时目录下的 main.swift，然后用 `swiftc -DFIXTURE plugins/messages/Contract.swift 临时目录/main.swift -o 临时目录/test` 编译并运行生成的 test。
