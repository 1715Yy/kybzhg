#!/usr/bin/env bash

# backup.sh 传参 a 自动还原； 传参 m 手动还原； 传参 f 强制更新面板 app 文件及 cloudflared 文件，并备份数据至成备份库。
# 如是 IPv6 only 或者大陆机器，需要 Github 加速网，可自行查找放在 GH_PROXY 处 ，如 https://mirror.ghproxy.com/ ，能不用就不用，减少因加速网导致的故障。

GH_PROXY=
GH_PAT=
GH_BACKUP_USER=
GH_EMAIL=
GH_REPO=
SYSTEM=
ARCH=
WORK_DIR=
DAYS=5
IS_DOCKER=
DASHBOARD_VERSION=

########

# Serialize database operations with restore, backup and session cleanup.
if [ "${NZ_DB_MAINTENANCE_LOCK_HELD:-}" != 1 ]; then
  command -v flock >/dev/null || { echo "flock unavailable; abort database operation" >&2; exit 1; }
  export NZ_DB_MAINTENANCE_LOCK_HELD=1
  exec flock -n -E 75 "${WORK_DIR}/.database-maintenance.lock" bash "$0" "$@"
fi


# version: 2024.12.18

warning() { echo -e "\033[31m\033[01m$*\033[0m"; }  # 红色
error() { echo -e "\033[31m\033[01m$*\033[0m" && exit 1; } # 红色
info() { echo -e "\033[32m\033[01m$*\033[0m"; }   # 绿色
hint() { echo -e "\033[33m\033[01m$*\033[0m"; }   # 黄色

cmd_systemctl() {
  local ENABLE_DISABLE=$1
  if [ "$ENABLE_DISABLE" = 'enable' ]; then
    if [ "$SYSTEM" = 'Alpine' ]; then
      local TRY=5
      until [ $(systemctl is-active nezha-dashboard) = 'active' ]; do
        systemctl stop nezha-dashboard; sleep 1
        systemctl start nezha-dashboard
        ((TRY--))
        [ "$TRY" = 0 ] && break
      done
      cat > /etc/local.d/nezha-dashboard.start << ABC
#!/usr/bin/env bash

systemctl start nezha-dashboard
ABC
      chmod +x /etc/local.d/nezha-dashboard.start
      rc-update add local >/dev/null 2>&1
    else
      systemctl enable --now nezha-dashboard
    fi

  elif [ "$ENABLE_DISABLE" = 'disable' ]; then
    if [ "$SYSTEM" = 'Alpine' ]; then
      systemctl stop nezha-dashboard
      rm -f /etc/local.d/nezha-dashboard.start
    else
      systemctl disable --now nezha-dashboard
    fi
  fi
}

# 运行备份脚本时，自锁一定时间以防 Github 缓存的原因导致数据马上被还原
touch $(awk -F '=' '/NO_ACTION_FLAG/{print $2; exit}' $WORK_DIR/restore.sh)1

# 手自动标志
[ "$1" = 'a' ] && WAY=Scheduled || WAY=Manualed
[ "$1" = 'f' ] && WAY=Manualed && FORCE_UPDATE=true

# 检查更新面板主程序 app 及 cloudflared
if [ -z "$DASHBOARD_VERSION" ]; then
  cd $WORK_DIR
  DASHBOARD_NOW=$(./app -v)
  DASHBOARD_LATEST=$(wget -qO- https://api.github.com/repos/nezhahq/nezha/releases/latest | awk -F '"' '/tag_name/{print $4}')
  [ "v${DASHBOARD_NOW}" != "$DASHBOARD_LATEST" ] && DASHBOARD_UPDATE=true
elif [[ "$DASHBOARD_VERSION" =~ [0-9]{1}\.[0-9]{1,2}\.[0-9]{1,2}$ ]]; then
  cd $WORK_DIR
  DASHBOARD_NOW=$(./app -v)
  DASHBOARD_LATEST=$(sed 's/v//; s/^/v&/' <<< "$DASHBOARD_VERSION")
  [ "v${DASHBOARD_NOW}" != "$DASHBOARD_LATEST" ] && DASHBOARD_UPDATE=true
else
  error "The DASHBOARD_VERSION variable should be in a format like v0.00.00, please check."
fi

CLOUDFLARED_NOW=$(./cloudflared -v | awk '{for (i=0; i<NF; i++) if ($i=="version") {print $(i+1)}}')
CLOUDFLARED_LATEST=$(wget -qO- https://api.github.com/repos/cloudflare/cloudflared/releases/latest | awk -F '"' '/tag_name/{print $4}')
[[ "$CLOUDFLARED_LATEST" =~ ^20[0-9]{2}\.[0-9]{1,2}\.[0-9]+$ && "$CLOUDFLARED_NOW" != "$CLOUDFLARED_LATEST" ]] && CLOUDFLARED_UPDATE=true

# 检测是否有设置备份数据
if [[ -n "$GH_REPO" && -n "$GH_BACKUP_USER" && -n "$GH_EMAIL" && -n "$GH_PAT" ]]; then
  IS_PRIVATE="$(wget -qO- --header="Authorization: token $GH_PAT" https://api.github.com/repos/$GH_BACKUP_USER/$GH_REPO | sed -n '/"private":/s/.*:[ ]*\([^,]*\),/\1/gp')"
  if [ "$?" != 0 ]; then
    warning "\n Could not connect to Github. Stop backup. \n"
  elif [ "$IS_PRIVATE" != true ]; then
    warning "\n This is not exist nor a private repository. \n"
  else
    IS_BACKUP=true
  fi
fi

# 分步骤处理
if [[ "${DASHBOARD_UPDATE}${CLOUDFLARED_UPDATE}${IS_BACKUP}${FORCE_UPDATE}" =~ true ]]; then
  # 更新面板主程序
  if [[ "${DASHBOARD_UPDATE}${FORCE_UPDATE}" =~ 'true' ]]; then
    hint "\n Renew dashboard app to $DASHBOARD_LATEST \n"
    # v0 用 naiba/nezha 老仓库, v1+ 用 nezhahq/nezha 新仓库
    if [[ "$DASHBOARD_VERSION" =~ ^0\. ]]; then
      wget -O /tmp/dashboard.zip ${GH_PROXY}https://github.com/naiba/nezha/releases/download/$DASHBOARD_LATEST/dashboard-linux-$ARCH.zip
    else
      wget -O /tmp/dashboard.zip ${GH_PROXY}https://github.com/nezhahq/nezha/releases/download/$DASHBOARD_LATEST/dashboard-linux-$ARCH.zip
    fi
    unzip -o /tmp/dashboard.zip -d /tmp
    chmod +x /tmp/dashboard-linux-$ARCH
    if [ -s /tmp/dashboard-linux-$ARCH ]; then
      info "\n Restart Nezha Dashboard \n"
      if [ "$IS_DOCKER" = 1 ]; then
        supervisorctl stop nezha >/dev/null 2>&1
        sleep 10
        mv -f /tmp/dashboard-linux-$ARCH $WORK_DIR/app
        supervisorctl start nezha >/dev/null 2>&1
      else
        cmd_systemctl disable >/dev/null 2>&1
        sleep 10
        mv -f /tmp/dashboard-linux-$ARCH $WORK_DIR/app
        cmd_systemctl enable >/dev/null 2>&1
      fi
    fi
    rm -rf /tmp/dist /tmp/dashboard.zip
  fi

  # 更新 cloudflared
  if [[ "${CLOUDFLARED_UPDATE}${FORCE_UPDATE}" =~ 'true' ]]; then
    hint "\n Renew Cloudflared to $CLOUDFLARED_LATEST \n"
    wget -O /tmp/cloudflared ${GH_PROXY}https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-$ARCH && chmod +x /tmp/cloudflared
    if [ -s /tmp/cloudflared ]; then
      info "\n Restart Argo \n"
      if [ "$IS_DOCKER" = 1 ]; then
        supervisorctl stop argo >/dev/null 2>&1
        mv -f /tmp/cloudflared $WORK_DIR/
        supervisorctl start argo >/dev/null 2>&1
      else
        cmd_systemctl disable >/dev/null 2>&1
        mv -f /tmp/cloudflared $WORK_DIR/
        cmd_systemctl enable >/dev/null 2>&1
      fi
    fi
  fi

  # 克隆备份仓库，压缩备份文件，上传更新
  if [ "$IS_BACKUP" = 'true' ]; then
    # 备份前先停掉面板，设置 git 环境变量，减少系统开支
    if [ "$IS_DOCKER" != 1 ]; then
      cmd_systemctl disable >/dev/null 2>&1
      git config --global core.bigFileThreshold 1k
      git config --global core.compression 0
      git config --global advice.detachedHead false
      git config --global pack.threads 1
      git config --global pack.windowMemory 50m
    else
      supervisorctl stop nezha >/dev/null 2>&1
    fi
    sleep 10
    # [fix 2026-11-10] 强制 sqlite WAL checkpoint, 确保数据落盘后再 dump
    # 否则 nezha 停服务后, WAL 中的未合并数据会丢失, 导致备份变小/损坏
    sqlite3 "data/sqlite.db" "PRAGMA wal_checkpoint(TRUNCATE);" 2>/dev/null
    # [fix 2026-11-10] 备份前完整性校验, 损坏则中止备份 (不打包损坏的 db)
    INTEGRITY=$(sqlite3 "data/sqlite.db" "PRAGMA integrity_check;" 2>/dev/null | head -1)
    if [ "$INTEGRITY" != "ok" ]; then
      warning "\n [safety-check] sqlite.db integrity check failed: $INTEGRITY. Abort backup. \n"
      rm -f /tmp/tmp.sql /tmp/new.sqlite.db
      if [ "$IS_DOCKER" = 1 ]; then
        supervisorctl start nezha >/dev/null 2>&1
      else
        cmd_systemctl enable >/dev/null 2>&1
      fi
      exit 1
    fi

    # [add 2026-12-19] 清理 7 天前的 online_sessions 历史会话,防止 sqlite.db 只涨不缩
    sqlite3 "data/sqlite.db" "DELETE FROM online_sessions WHERE created_at < datetime('now','-7 days');" 2>/dev/null
    echo "[cleanup] online_sessions older than 7 days deleted"

    # 优化数据库，感谢 longsays 的脚本
    # [fix 2026-06-30] 修复 $? 检查 bug + 验证新库非空再覆盖,防止空库覆盖原库
    
    # 1. 导出数据
    sqlite3 "data/sqlite.db" <<EOF
.output /tmp/tmp.sql
.dump
.quit
EOF
    EXPORT_STATUS=$?
    
    if [ $EXPORT_STATUS -ne 0 ] || [ ! -s /tmp/tmp.sql ]; then
      echo "Data export failed (status=$EXPORT_STATUS, sql_size=$(stat -c%s /tmp/tmp.sql 2>/dev/null || echo 0))!"
      echo "[safety-check] Abort backup, keep original sqlite.db, restart nezha and exit"
      rm -f /tmp/tmp.sql
      # [fix 2026-11-10] dump 失败时真的退出,不再继续打包空库/残库推上 GitHub
      if [ "$IS_DOCKER" = 1 ]; then
        supervisorctl start nezha >/dev/null 2>&1
      else
        cmd_systemctl enable >/dev/null 2>&1
      fi
      exit 1
    else
      # 2. 导入到新库
      rm -f /tmp/new.sqlite.db
      sqlite3 "/tmp/new.sqlite.db" <<EOF
.read /tmp/tmp.sql
.quit
EOF
      IMPORT_STATUS=$?
      
      if [ $IMPORT_STATUS -ne 0 ]; then
        echo "Data import failed (status=$IMPORT_STATUS)!"
        echo "[safety-check] Abort database optimization, keep original sqlite.db"
        rm -f /tmp/new.sqlite.db /tmp/tmp.sql
      else
        # 3. 验证新库有数据 (表数 > 5 且 servers 表行数 > 0)
        NEW_TABLE_COUNT=$(sqlite3 "/tmp/new.sqlite.db" "SELECT COUNT(*) FROM sqlite_master WHERE type='table';" 2>/dev/null || echo 0)
        NEW_SERVER_COUNT=$(sqlite3 "/tmp/new.sqlite.db" "SELECT COUNT(*) FROM servers;" 2>/dev/null || echo 0)
        
        if [ "$NEW_TABLE_COUNT" -gt 5 ] && [ "$NEW_SERVER_COUNT" -gt 0 ]; then
          # 验证通过,安全覆盖
          mv -f "/tmp/new.sqlite.db" "data/sqlite.db"
          sqlite3 "data/sqlite.db" 'VACUUM;'
          echo "Database migration and optimisation complete! (tables=$NEW_TABLE_COUNT, servers=$NEW_SERVER_COUNT)"
        else
          # 新库为空,拒绝覆盖
          echo "[safety-check] New database is empty (tables=$NEW_TABLE_COUNT, servers=$NEW_SERVER_COUNT), abort overwrite!"
          echo "[safety-check] Keep original sqlite.db, removing empty new.db"
          rm -f /tmp/new.sqlite.db
        fi
        
        # 清理临时文件
        rm -f /tmp/tmp.sql
      fi
    fi

    # 克隆现有备份库
    [ -d /tmp/$GH_REPO ] && rm -rf /tmp/$GH_REPO
    git clone https://$GH_PAT@github.com/$GH_BACKUP_USER/$GH_REPO.git --depth 1 --quiet /tmp/$GH_REPO

    # 压缩备份数据，只备份 data/ 目录下的 config.yaml 和 sqlite.db； resource/ 目录下名字有 custom 的自定义主题文件夹
    # [modify 2026-06-23] 排除 data/tsdb/ 时序数据库（约占 90% 体积），备份数据量从 40MB 降到约 3MB
    # [modify 2026-06-23] 改用 gzip -9 极限压缩，再省 10%-15%
    # [modify 2026-06-23] 还原时 tsdb 会由 agent 重新上报自动重建，不影响监控数据展示
    if [ -d /tmp/$GH_REPO ]; then
      # [fix 2026-11-10] 打包前再次校验 sqlite.db 大小 (>100KB 才认为是有效数据库)
      # 防止 backup.sh 走到打包这一步时 sqlite.db 已被异常清空,导致推送几KB的损坏备份
      DB_SIZE=$(stat -c%s "data/sqlite.db" 2>/dev/null || echo 0)
      if [ "$DB_SIZE" -lt 102400 ]; then
        warning "\n [safety-check] sqlite.db too small ($DB_SIZE bytes < 100KB), abort backup to avoid pushing corrupt file. \n"
        rm -rf /tmp/$GH_REPO
        if [ "$IS_DOCKER" = 1 ]; then
          supervisorctl start nezha >/dev/null 2>&1
        else
          cmd_systemctl enable >/dev/null 2>&1
        fi
        exit 1
      fi
      TIME=$(date "+%Y-%m-%d-%H:%M:%S")
      echo "↓↓↓↓↓↓↓↓↓↓ dashboard-$TIME.tar.gz list ↓↓↓↓↓↓↓↓↓↓"
      [ -d "resource" ] && find resource/ -type d -name "*custom*" | tar --exclude='data/tsdb' -cf - -T- data/ | gzip -9 > /tmp/$GH_REPO/dashboard-$TIME.tar.gz || tar --exclude='data/tsdb' -cf - data/ | gzip -9 > /tmp/$GH_REPO/dashboard-$TIME.tar.gz
      echo -e "↑↑↑↑↑↑↑↑↑↑ dashboard-$TIME.tar.gz list ↑↑↑↑↑↑↑↑↑↑"
      echo "[backup-size] $(du -h /tmp/$GH_REPO/dashboard-$TIME.tar.gz | awk '{print $1}') (tsdb excluded, gzip -9)"

            # 更新备份 Github 库 (清理旧备份由独立 cron 在 30 分钟后执行)
      cd /tmp/$GH_REPO
      [ -e ./.git/index.lock ] && rm -f ./.git/index.lock
      echo "dashboard-$TIME.tar.gz" > README.md
      git config --global user.name $GH_BACKUP_USER
      git config --global user.email $GH_EMAIL
      git checkout --orphan tmp_work
      git add .
      git commit -m "$WAY at $TIME ."
      git push -f -u origin HEAD:main --quiet
      IS_UPLOAD="$?"
      cd ..
      rm -rf $GH_REPO
      if [ "$IS_UPLOAD" = 0 ]; then
        echo "dashboard-$TIME.tar.gz" > $WORK_DIR/dbfile
        info "\n Succeed to upload the backup files dashboard-$TIME.tar.gz to Github.\n"
        # [add 2026-06-30] 备份成功后立即触发 cleanup,删最旧 1 个(保留 4+)
        # 无论是自动备份(cron 触发)还是手动备份,都会执行 cleanup
        if [ -x $WORK_DIR/cleanup_old_backups.sh ]; then
          info "\n [backup] Triggering cleanup_old_backups.sh...\n"
          bash $WORK_DIR/cleanup_old_backups.sh
        else
          hint "\n [backup] cleanup_old_backups.sh not found, skip cleanup.\n"
        fi
      else
        rm -f $(awk -F '=' '/NO_ACTION_FLAG/{print $2; exit}' $WORK_DIR/restore.sh)*
        hint "\n Failed to upload the backup files dashboard-$TIME.tar.gz to Github.\n"
      fi
    fi
  fi
fi

if [ "$IS_DOCKER" = 1 ]; then
  supervisorctl start nezha >/dev/null 2>&1
  [ $(supervisorctl status all | grep -c "RUNNING") = $(grep -c '\[program:.*\]' /etc/supervisor/conf.d/damon.conf) ] && info "\n All programs started! \n" || error "\n Failed to start program! \n"
else
  cmd_systemctl enable >/dev/null 2>&1
  [ "$(systemctl is-active nezha-dashboard)" = 'active' ] && info "\n Nezha dashboard started! \n" || error "\n Failed to start Nezha dashboard! \n"
fi
