@echo off
rem 配布物の場所の設定（p261002-01）。起動用の cmd と試験スクリプトが読む
rem %~dp0 はこのファイルの置き場所。配布物をどこに置いても、そのまま動く
rem モデルが別の場所にあるときは、LLM_MODEL_DIR だけを書き換える（例: set "LLM_MODEL_DIR=C:\AI-models"）
set "LLM_MODEL_DIR=%~dp0models"
rem エージェントの作業フォルダと空のホーム
set "LLM_WORK_DIR=%~dp0work"
rem 使う llama.cpp。auto は Intel GPU が見えれば Vulkan 版、見えなければ CPU 版
rem 固定するときは llama.cpp-b12359-vulkan / llama.cpp-b12359-cpu / llama.cpp-b12359-cuda
set "LLM_BACKEND=auto"
rem llama-server のポート。ほかのプログラムが 11434 を使っていて起動できないときだけ書き換える（例: set "LLM_PORT=11435"）
set "LLM_PORT=11434"
rem start-agent -Agent server が待ち受けるアドレス。0.0.0.0,:: は IPv4 と IPv6 の両方（API キーなしで、届く相手は誰でも使える）
rem この PC だけにするときは 127.0.0.1 に書き換える
set "LLM_HOST=0.0.0.0,::"
