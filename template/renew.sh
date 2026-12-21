#!/usr/bin/env bash

# renew.sh 用于在线同步最新的 backup.sh 和 restore.sh 脚本
# 如是 IPv6 only 或者大陆机器，需要 Github 加速网，可自行查找放在 GH_PROXY 处 ，如 https://mirror.ghproxy.com/ ，能不用就不用，减少因加速网导致的故障。
# [modify 2026-06-23] 自动同步源已切到本仓库，每日 3:30 拉取最新 template/*.sh

GH_PROXY=
WORK_DIR=
TEMP_DIR=

########

# 自定义字体彩色，read 函数
warning() { echo -e "\033[31m\033[01m$*\033[0m"; }  # 红色
error() { echo -e "\033[31m\033[01m$*\033[0m" && exit 1; } # 红色
info() { echo -e "\033[32m\033[01m$*\033[0m"; }   # 绿色
hint() { echo -e "\033[33m\033[01m$*\033[0m"; }   # 黄色

trap "rm -rf $TEMP_DIR; echo -e '\n' ;exit" INT QUIT TERM EXIT

mkdir -p $TEMP_DIR

# 在线更新 renew.sh，backup.sh 和 restore.sh 文件
for i in {renew,backup,restore}; do
  if [ -s $WORK_DIR/$i.sh ]; then
    sed -n '1,/^########/p' $WORK_DIR/$i.sh > $TEMP_DIR/$i.sh
    wget -qO- ${GH_PROXY}https://raw.githubusercontent.com/1715Yy/kybzhg/main/template/$i.sh | sed '1,/^########/d' >> $TEMP_DIR/$i.sh
    [ $(wc -l $TEMP_DIR/$i.sh | awk '{print $1}') -gt 20 ] && chmod +x $TEMP_DIR/$i.sh && mv -f $TEMP_DIR/$i.sh $WORK_DIR/ && info "\n Update $i.sh Successful. \n" || warning "\n Update $i.sh failed.\n" 
  fi
done
# Install daily session cleanup only after both database scripts use the shared lock.
if grep -q 'NZ_DB_MAINTENANCE_LOCK_HELD' "$WORK_DIR/backup.sh" 2>/dev/null && \
   grep -q 'NZ_DB_MAINTENANCE_LOCK_HELD' "$WORK_DIR/restore.sh" 2>/dev/null; then
  SESSION_TMP=$(mktemp "$WORK_DIR/.clear-sessions.XXXXXX") || SESSION_TMP=
  if [ -n "$SESSION_TMP" ]; then
    if wget -qO "$SESSION_TMP" "${GH_PROXY}https://raw.githubusercontent.com/1715Yy/kybzhg/main/template/clear_online_sessions.sh" && \
       [ -s "$SESSION_TMP" ] && bash -n "$SESSION_TMP"; then
      chmod 700 "$SESSION_TMP" && mv -f "$SESSION_TMP" "$WORK_DIR/clear_online_sessions.sh"
      if [ -w /etc/crontab ]; then
        sed -i '\|# nezha-online-sessions-cleanup$|s@^\*/5 \* \* \* \* root bash @0 3 * * * root bash @' /etc/crontab
      fi
      if [ -s "$WORK_DIR/clear_online_sessions.sh" ] && [ -w /etc/crontab ] && ! grep -Fq '# nezha-online-sessions-cleanup' /etc/crontab; then
        echo "0 3 * * * root bash $WORK_DIR/clear_online_sessions.sh --scheduled >> $WORK_DIR/online_sessions_cleanup.log 2>&1 # nezha-online-sessions-cleanup" >> /etc/crontab
      fi
    else
      rm -f "$SESSION_TMP"
      echo "Session cleanup download failed; existing version unchanged" >&2
    fi
  fi
fi
