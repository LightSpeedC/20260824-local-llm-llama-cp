param(
	# pi・opencode・claude（npm 版）・claude-exe（単体の claude.exe）・server（llama-server だけ）・bench（Vulkan 版と CPU 版で速さを測る）
	# 省くと、一覧から番号で選ぶ
	[ValidateSet('', 'pi', 'opencode', 'claude', 'claude-exe', 'server', 'bench')][string]$Agent = '',
	# モデルのファイル名に含まれる語（例: gemma-4-E4B-it-Q4_K_M）。省くと、モデルの置き場を探して一覧から番号で選ぶ
	[string]$Model = '',
	[int]$Ctx = 65536,
	# 0 なら config.cmd の LLM_PORT、無ければ環境変数 LLM_PORT、それも無ければ 11434
	[int]$Port = 0,
	# エージェントが作業するフォルダ。空なら work の下の project
	[string]$WorkDir = ''
)
# llama-server を立て、エージェントをそれに繋いで開く。エージェントを閉じたらサーバも止める（p261002-01）
# サーバの設定は試験と同じ（思考なし・差し替えたテンプレートがあれば使う）
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'paths.ps1')
if (-not $Port) { $Port = $LlmPort }
$utf8 = New-Object Text.UTF8Encoding($false)

# 一覧を出し、番号で選ばせて、選んだ位置（0 始まり）を返す
function Read-LlmChoice([string]$title, [string[]]$items) {
	Write-Host $title
	for ($i = 0; $i -lt $items.Count; $i++) { Write-Host ('  {0,2}  {1}' -f ($i + 1), $items[$i]) }
	while ($true) {
		$n = 0
		if ([int]::TryParse((Read-Host '番号'), [ref]$n) -and $n -ge 1 -and $n -le $items.Count) { return $n - 1 }
		Write-Host "1 から $($items.Count) の番号を入れてください"
	}
}
if (-not $Agent) {
	$agents = 'claude', 'claude-exe', 'pi', 'opencode', 'server', 'bench'
	$agentNotes = 'Claude Code（npm 版）', 'Claude Code（単体の claude.exe）', 'Pi', 'OpenCode', 'llama-server だけ', 'Vulkan 版と CPU 版で速さを測る'
	$Agent = $agents[(Read-LlmChoice 'エージェントを選んでください' @(0..5 | ForEach-Object { '{0,-10} {1}' -f $agents[$_], $agentNotes[$_] }))]
}
$show = { param($s) $s.Replace($LlmRoot.TrimEnd('\'), '<配布先>').Replace($env:USERPROFILE, '~') }
$existingServer = $false
$name = ''
if (-not (Test-LlmPortFree $Port)) {
	if (Test-LlmServerRunning $Port) {
		$existingServer = $true
		$runningModel = Get-LlmRunningModel $Port
		if (-not $Model -and $runningModel) {
			$name = $runningModel
		} elseif ($Model) {
			$name = $Model
		}
		Write-Host "ポート $Port で llama-server が稼働しています。既存のサーバを使用します（モデル: $name）"
	} else {
		$who = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue | Select-Object -First 1 | ForEach-Object { (Get-Process -Id $_.OwningProcess -ErrorAction SilentlyContinue).ProcessName }
		$whoText = if ($who) { "（$who が使っています）" } else { '' }
		throw "ポート $Port は使用中です$whoText。そのプログラムを止めるか、別のポートを使ってください"
	}
}

$m = $null
if (-not $existingServer) {
	if ($Model) {
		$m = Get-ChildItem $LlmModelDir -Recurse -Filter *.gguf | Where-Object { $_.BaseName -like "*$Model*" -and $_.Name -notmatch 'mmproj' } | Select-Object -First 1
		if (-not $m) { throw "モデルが見つかりません: $Model（場所: $LlmModelDir）" }
	} else {
		$all = @(Get-ChildItem $LlmModelDir -Recurse -Filter *.gguf -ErrorAction SilentlyContinue | Where-Object { $_.Name -notmatch 'mmproj' } | Sort-Object BaseName)
		if (-not $all) { throw "モデルが見つかりません（場所: $LlmModelDir）" }
		$m = $all[(Read-LlmChoice "モデルを選んでください（場所: $LlmModelDir）" @($all | ForEach-Object { '{0,6:N2} GB  {1}' -f ($_.Length / 1GB), $_.BaseName }))]
	}
	$name = $m.BaseName
}

if ($Agent -eq 'bench') {
	if (-not $m) { throw "bench の実行にはモデルのファイルが必要です" }
	foreach ($b in 'llama.cpp-b13264-vulkan', 'llama.cpp-b13264-cpu') {
		$bench = Join-Path $LlmRoot "bin/$b/llama-bench.exe"
		if (-not (Test-Path $bench)) { continue }
		Write-Host "=== $b / $name"
		& $bench -m $m.FullName -p 512 -n 64 -r 2
	}
	return
}

if ($Agent -eq 'server') {
	if ($existingServer) {
		Write-Host "llama-server はすでにポート $Port で起動しています"
		Write-Host "接続先: http://127.0.0.1:$Port/v1"
		return
	}
	$backend = Resolve-LlmBackend $LlmBackend
	$llmDevices = Get-LlmDevices $backend
	$exe = Join-Path $LlmRoot "bin/$backend/llama-server.exe"
	if (-not (Test-Path $exe)) { throw "llama-server が見つかりません: bin/$backend" }
	$ngl = Get-LlmGpuArgs $backend $m.Length $llmDevices
	$tpl = Join-Path $PSScriptRoot "templates/$name.jinja"
	$tplArg = if (Test-Path $tpl) { "--chat-template-file `"$tpl`"" } else { '' }
	$argList = "-m `"$($m.FullName)`" -c $Ctx -np 1 $ngl -nkvo -ctk q8_0 -ctv q8_0 -fa on $tplArg --reasoning off --alias $name --host `"$LlmHost`" --port $Port"
	Write-Host "モデル: $name"
	Write-Host "llama.cpp: $backend"
	Write-Host 'llama-server を開きます。止めるときは Ctrl+C'
	foreach ($u in Get-LlmListenUrls $LlmHost $Port) { Write-Host "接続先: $u" }
	if ($LlmHost -ne '127.0.0.1') { Write-Host '注意: API キーなしで公開しています。届く相手は誰でも使えます' }
	Start-Process -FilePath $exe -ArgumentList $argList -NoNewWindow -Wait
	return
}

$srv = $null
if (-not $existingServer) {
	$backend = Resolve-LlmBackend $LlmBackend
	$llmDevices = Get-LlmDevices $backend
	$exe = Join-Path $LlmRoot "bin/$backend/llama-server.exe"
	if (-not (Test-Path $exe)) { throw "llama-server が見つかりません: bin/$backend" }
	$ngl = Get-LlmGpuArgs $backend $m.Length $llmDevices
	$tpl = Join-Path $PSScriptRoot "templates/$name.jinja"
	$tplArg = if (Test-Path $tpl) { "--chat-template-file `"$tpl`"" } else { '' }
	$argList = "-m `"$($m.FullName)`" -c $Ctx -np 1 $ngl -nkvo -ctk q8_0 -ctv q8_0 -fa on $tplArg --reasoning off --alias $name --host 127.0.0.1 --port $Port"
	Write-Host "モデル: $name"
	Write-Host "llama.cpp: $backend"

	$logDir = Join-Path $LlmRoot 'logs/start-agent'
	New-Item -ItemType Directory -Force $logDir | Out-Null
	$srvLog = Join-Path $logDir "$(Get-Date -Format 'yyyyMMdd-HHmmss')-$name-server.log"
	# エージェントと同じ窓で起動する。窓を × で閉じると、窓につながる llama-server にも閉じる知らせが届いて終わる
	# 出力はログへ送り、エージェントの画面に混ぜない
	$srv = Start-Process -FilePath $exe -ArgumentList $argList -PassThru -NoNewWindow -RedirectStandardError $srvLog -RedirectStandardOutput "$srvLog.out"
	# この PowerShell が強制終了・異常終了しても、OS が llama-server を止める
	try { Add-LlmKillOnClose $srv } catch { Write-Host "（llama-server を窓と一緒に止める設定ができませんでした: $($_.Exception.Message)）" }
}

try {
	if ($srv) {
		Write-Host 'llama-server を起動しています…'
		$ready = $false
		for ($i = 0; $i -lt 300; $i++) {
			Start-Sleep -Seconds 2
			if ($srv.HasExited) { break }
			try { $h = Invoke-RestMethod "http://127.0.0.1:$Port/health" -TimeoutSec 2; if ($h.status -eq 'ok') { $ready = $true; break } } catch {}
		}
		if (-not $ready) { throw "llama-server が起動しません。ログ: $(& $show $srvLog)" }
	}

	# エージェントは配布物の node を使う。設定は work の下の空のホームに置き、利用者のいつもの設定には触れない
	$env:PATH = (Join-Path $LlmRoot 'bin/node') + ';' + $env:PATH
	$home2 = Join-Path $LlmAgentHome $Agent
	New-Item -ItemType Directory -Force $home2 | Out-Null
	if (-not $WorkDir) { $WorkDir = Join-Path (Split-Path $LlmSandbox) 'project' }
	New-Item -ItemType Directory -Force $WorkDir | Out-Null
	Set-Location $WorkDir
	Write-Host "作業フォルダ: $(& $show $WorkDir)"
	switch ($Agent) {
		'pi' {
			$cfg = @{ providers = @{ llamacpp = @{ baseUrl = "http://127.0.0.1:$Port/v1"; api = 'openai-completions'; apiKey = 'llamacpp'; models = @(@{ id = $name }) } } }
			[IO.File]::WriteAllText((Join-Path $home2 'models.json'), ($cfg | ConvertTo-Json -Depth 6), $utf8)
			$env:PI_CODING_AGENT_DIR = $home2
			& pi.cmd --provider llamacpp --model $name
		}
		'opencode' {
			$cfg = @{ '$schema' = 'https://opencode.ai/config.json'; provider = @{ llamacpp = @{ npm = '@ai-sdk/openai-compatible'; name = 'llama.cpp'; options = @{ baseURL = "http://127.0.0.1:$Port/v1"; apiKey = 'llamacpp' }; models = @{ $name = @{ name = $name; tool_call = $true; limit = @{ context = $Ctx; output = 4096 } } } } }; model = "llamacpp/$name" }
			$cfgPath = Join-Path $home2 'opencode.json'
			[IO.File]::WriteAllText($cfgPath, ($cfg | ConvertTo-Json -Depth 8), $utf8)
			$env:OPENCODE_CONFIG = $cfgPath
			chcp 65001
			& opencode.cmd -m "llamacpp/$name"
		}
		{ $_ -in 'claude', 'claude-exe' } {
			# Claude Code は llama-server の Anthropic 形式の口へ直接繋ぐ。ホームを空にして、いつもの設定・メモリを読ませない
			$env:USERPROFILE = $home2; $env:HOME = $home2
			$env:ANTHROPIC_BASE_URL = "http://127.0.0.1:$Port"
			$env:ANTHROPIC_AUTH_TOKEN = 'llamacpp'
			$env:ANTHROPIC_MODEL = $name
			$env:ANTHROPIC_SMALL_FAST_MODEL = $name
			$env:CLAUDE_CODE_MAX_CONTEXT_TOKENS = "$Ctx"
			$env:API_TIMEOUT_MS = '600000'
			$env:CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC = '1'
			# 帰属ヘッダを切る。付けたままだと、E4B の読みが 35 秒前後のところ 1 回だけ 380 秒かかった（i261003-01）
			$env:CLAUDE_CODE_ATTRIBUTION_HEADER = '0'
			$env:CLAUDE_CODE_USE_POWERSHELL_TOOL = $null
			if ($Agent -eq 'claude') { & claude.cmd } else { & (Join-Path $LlmRoot 'bin/claude/claude.exe') }
		}
	}
} finally {
	if ($srv -and -not $srv.HasExited) {
		taskkill /PID $srv.Id /T /F | Out-Null
		Write-Host 'llama-server を止めました'
	}
}
