#!/usr/bin/env bash
# 仅对代码类提问注入 CodeGraph 上下文，避免文档/流程问题浪费 token
payload=$(cat)
prompt=$(printf '%s' "$payload" | node -e 'let s="";process.stdin.on("data",d=>s+=d);process.stdin.on("end",()=>{try{process.stdout.write(JSON.parse(s).prompt||"")}catch(e){}})')
if printf '%s' "$prompt" | grep -qiE '代码|函数|接口|权限|路由|组件|测试|报错|异常|bug|修复|实现|重构|调用|依赖|字段|数据库|索引|src/|\.js|\.vue|\.ts|codegraph|symbol|refactor|implement|function|class|component|route|unit test|api|schema|mongo|sql|where is|how does|`[^`]+`|[A-Za-z0-9_./-]+\.(js|vue|ts|json|md|yml|yaml|sh)' \
  || printf '%s' "$prompt" | grep -qE '[A-Za-z][A-Za-z0-9]*(_[A-Za-z0-9]+)+|\b[a-z]+[A-Z][A-Za-z0-9]*\b'; then
  printf '%s' "$payload" | codegraph prompt-hook
fi
