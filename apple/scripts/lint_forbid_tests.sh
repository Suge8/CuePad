# lint_forbid.sh 里只管测试的那几条：测试与合并检查就在用户正用着的机器上跑，不许碰到他的数据、前台与屏幕。由 lint.sh source 进来，不单独跑。

# 测试宿主就是正式版的 App 身份，.standard 就是正式版的偏好域
FORBID_IN="App/Tests CuePadKit/Tests" forbid "测试不碰 UserDefaults.standard：测试宿主就是正式版的 App 身份，读写的是真实偏好域；用库目录里具名的域（App/Tests/IsolationTests.swift）" \
  '\bUserDefaults\.standard\b'
FORBID_IN="App/Tests CuePadKit/Tests" forbid "测试只用替身，不向别的应用发键鼠事件、不起界面自动化：发出去的事件落在用户正在用的前台应用上。全局热键真按下去的那一下只能人工验" \
  '\b(?:CGEvent|CGEventPost|XCUIApplication|NSAppleScript|AXUIElementPerformAction)\b'
FORBID_IN="App/Tests/UI" forbid "Mac 测试摆窗口用 TestWindow（Tests/UI/TestWindow.swift）：手拼的会弹到正用着这台 Mac 的人眼前，合并检查也在他的机器上跑；带标题栏的还多出一条产品里没有的横底" \
  '\bNSWindow\('
