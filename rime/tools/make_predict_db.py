#!/usr/bin/env python3
import os
import re
import subprocess
from collections import defaultdict

import argparse
parser = argparse.ArgumentParser(description="Build 3-tier Chinese next-word predict.db for Rime")
parser.add_argument("--zhs-tsv", default="predict-zhs.tsv", help="Base single-char prediction TSV (e.g. from rime-predict)")
parser.add_argument("--rime-dir", default=os.path.expanduser("~/.local/share/fcitx5/rime"), help="Rime directory containing cn_dicts/")
parser.add_argument("--out-tsv", default="predict_master.tsv", help="Intermediate merged TSV path")
parser.add_argument("--out-db", default="predict.db", help="Output Rime predict.db path")
parser.add_argument("--builder", default="./build_predict", help="Path to compiled build_predict binary")
_args = parser.parse_args()

ZHS_TSV = _args.zhs_tsv
BASE_DICT = os.path.join(_args.rime_dir, "cn_dicts", "base.dict.yaml")
EXT_DICT = os.path.join(_args.rime_dir, "cn_dicts", "ext.dict.yaml")
OUT_TSV = _args.out_tsv
OUT_DB = _args.out_db
BUILDER = _args.builder

# Curated high-frequency conversational + dev/AI/homelab/mobile next-phrase chains
CURATED = {
    # Everyday greetings & time
    "你好": ["请问", "在吗", "呀", "啊", "最近怎么样"],
    "早上": ["好", "见", "吃什么", "起不来"],
    "上午": ["好", "开会", "处理", "看下", "见"],
    "中午": ["好", "吃什么", "休息一下", "见"],
    "下午": ["好", "见", "开会", "再看", "处理"],
    "晚上": ["好", "见", "吃什么", "回去", "再看"],
    "今天": ["下午", "晚上", "早上", "天气", "怎么样", "发版"],
    "明天": ["上午", "下午", "早上", "见", "再看", "有空吗"],
    "后天": ["见", "上午", "下午", "再看"],
    "周末": ["愉快", "有空吗", "休息", "去哪"],
    "最近": ["怎么样", "挺忙的", "一直在", "发现"],
    # Everyday acknowledgements & chat
    "好的": ["收到", "没问题", "明白", "谢谢", "辛苦了", "马上处理"],
    "收到": ["了", "谢谢", "马上处理", "好的", "明白"],
    "明白": ["了", "好的", "收到", "马上改"],
    "谢谢": ["啦", "辛苦了", "大佬", "收到", "提醒"],
    "辛苦": ["看下", "啦", "了", "帮忙", "再确认一下"],
    "麻烦": ["看下", "帮我", "发一下", "确认一下", "测一下"],
    "不好意思": ["久等了", "刚看到", "麻烦了", "耽误你了"],
    "没关系": ["不客气", "没事", "慢慢来"],
    "没问题": ["好的", "交给我", "马上安排", "收到"],
    "没事": ["不用客气", "不着急", "慢慢来", "还好"],
    "正在": ["路上", "开会", "处理", "排查", "打包", "验证"],
    "刚": ["发完版", "到家", "到公司", "看到", "推上去", "测完"],
    "刚刚": ["看了一下", "发了", "试了一下", "推上去了", "测过了"],
    "马上": ["就好", "发版", "看下", "回来", "处理", "发你"],
    "稍等": ["一下", "我看下", "马上就好", "两分钟"],
    "一会": ["儿", "再看", "发你", "见", "聊聊"],
    "等会": ["看下", "再说", "发你", "我看看"],
    "晚点": ["再看", "回你", "发你", "一起"],
    "有空": ["看下", "帮我", "再说", "聊一下"],
    "现在": ["可以", "方便", "已经", "正在", "没事", "试试"],
    "目前": ["来看", "已经", "没有", "还在", "正常"],
    "暂时": ["没有", "不用", "先不动", "没问题", "可以"],
    "基本": ["搞定了", "没问题", "差不多了", "可以了", "正常"],
    "差不多": ["了", "搞定了", "可以了", "行"],
    # Connectors & modal words
    "其实": ["可以", "没有", "就是", "挺简单的", "不用"],
    "不过": ["现在", "感觉", "还是", "可以", "有点"],
    "但是": ["现在", "感觉", "有点", "我觉得", "还是", "不行"],
    "如果": ["可以", "没有", "需要", "有空", "不行", "方便的话"],
    "因为": ["现在", "之前", "这边", "这个", "没有"],
    "所以": ["现在", "可以", "先", "需要", "直接"],
    "然后": ["再", "直接", "看下", "发给我", "重启一下"],
    "另外": ["还有", "一个", "顺便", "这边"],
    "顺便": ["看下", "问下", "帮我", "测下", "改一下"],
    "或者": ["直接", "先", "换个", "用"],
    "而且": ["现在", "还", "很", "也", "比较"],
    "同时": ["也", "把", "支持", "同步"],
    "并且": ["支持", "自动", "已经", "可以"],
    "比如": ["说", "这个", "像", "打字"],
    "例如": ["说", "这个", "像", "输入"],
    "感觉": ["挺好的", "有点", "不太行", "不错", "可以", "很丝滑"],
    "觉得": ["挺好的", "可以", "不太行", "有点", "很不错", "没问题"],
    "确实": ["是", "有点", "挺好的", "不错", "很方便"],
    "应该": ["可以", "没有", "不会", "是的", "没问题", "快好了"],
    "可能": ["需要", "会有", "不太", "有点", "是因为"],
    "肯定": ["可以", "没问题", "是的", "不会"],
    "非常": ["好用", "不错", "感谢", "清楚", "丝滑", "方便"],
    "比较": ["重要", "好用", "方便", "稳定", "快", "舒服"],
    "特别": ["好用", "方便", "舒服", "快", "清楚"],
    "挺": ["好的", "好用的", "不错的", "快的", "舒服的"],
    "太": ["好了", "棒了", "爽了", "麻烦了", "慢了"],
    "怎么": ["回事", "办", "样", "弄", "处理", "感觉"],
    "为什么": ["会", "不能", "没有", "这样", "还是"],
    "什么": ["时候", "意思", "问题", "情况", "原因"],
    "哪里": ["有问题", "不对", "出问题了", "可以"],
    "这个": ["先不动", "问题", "方案", "功能", "挺好的", "可以"],
    "那个": ["问题", "方案", "链接", "文件", "功能"],
    "这些": ["问题", "功能", "改动", "配置", "词条"],
    "我们": ["一起", "先", "可以", "现在", "这边"],
    "你们": ["那边", "看看", "试一下", "觉得呢"],
    "我": ["们", "先", "觉得", "看看", "已经", "这边"],
    "你": ["看看", "试试", "觉得", "先", "那边", "好"],
    "可以": ["先测了", "直接", "试试", "看下", "的", "了"],
    "不能": ["直接", "这样", "用", "发", "老是"],
    "不用": ["客气", "管它", "谢", "改", "着急"],
    "没有": ["问题", "关系", "办法", "找到", "收到", "复现"],
    "没": ["问题", "啥问题", "复现", "关系", "事"],
    "需要": ["重新", "确认一下", "改一下", "重启", "安装", "更新"],
    "准备": ["发版", "提测", "开始", "上线", "出发"],
    "开始": ["测试", "打包", "处理", "同步", "构建"],
    "继续": ["优化", "排查", "推进", "测试", "分析"],
    "先": ["跑通", "这样吧", "看下", "不动", "试试", "备份"],
    "直接": ["用", "发", "装", "改", "看", "同步"],
    "重新": ["部署", "启动", "安装", "同步", "编译", "试一下"],
    "一下": ["吧", "看下", "确认", "缓存", "代码"],
    "稍微": ["等一下", "改一下", "调一下", "慢了点"],
    "发现": ["一个问题", "有个问题", "没有", "了", "其实"],
    "记得": ["同步", "备份", "测试", "发我", "看一下"],
    "注意": ["一下", "安全", "备份", "区分"],
    # Dev / AI / Mobile / Homelab high-frequency chains
    "为了": ["控产出", "确保", "避免", "方便", "防止", "兼容"],
    "已经": ["提测了", "搞定了", "发版了", "修复了", "上线了", "验证了"],
    "提测了": ["可以先测了", "辛苦看下", "没啥问题"],
    "搞定了": ["可以试试", "没啥问题", "辛苦看下"],
    "修复了": ["可以复测了", "辛苦看下", "没问题了"],
    "帮我": ["看下", "查下", "改下", "确认一下", "发一下", "测一下"],
    "发个": ["包", "PR", "截图", "链接", "新包", "TestFlight"],
    "提个": ["PR", "单", "建议", "Issue"],
    "看下": ["PR", "Diff", "报错", "效果", "日志", "Nginx"],
    "查下": ["Log", "日志", "原因", "报错", "配置"],
    "改下": ["UI", "代码", "配置", "文案", "样式"],
    "调下": ["API", "接口", "参数", "样式", "高度"],
    "跑下": ["CI", "单测", "脚本", "构建"],
    "清一下": ["缓存", "构建缓存", "数据", "日志"],
    "合一下": ["代码", "PR", "分支"],
    "切个": ["分支", "环境", "账号"],
    "打个": ["新包", "APK", "断点", "包"],
    "抓个包": ["看下", "分析下"],
    "连下": ["Tailscale", "NAS", "家里"],
    "开下": ["RustDesk", "VPN", "代理", "热点"],
    "重启下": ["服务", "Docker", "输入法", "电脑"],
    "问题": ["不大", "已修复", "定位到了", "解决了", "复现了"],
    "报错": ["信息", "日志", "截图", "发我看看"],
    "功能": ["已经", "很实用", "不错", "可以", "增强"],
    "同步": ["完成了", "一下", "到三端", "失败了"],
    "输入法": ["现在", "好用多了", "同步", "皮肤", "词库"],
    "手机": ["上", "端", "已经", "连接了", "同步"],
    "电脑": ["上", "端", "家里", "已经"],
    "家里": ["的电脑", "Mac", "网络", "NAS", "宽带"],
    "提测": ["了", "没问题", "通过了", "安排"],
    "发版": ["了", "前", "后", "记录"],
    "上线": ["了", "前", "验证", "没问题"],
    "复现": ["一下", "不了", "成功了", "步骤"],
    "验证": ["一下", "通过", "没问题", "完了"],
    "排查": ["一下", "根因", "日志", "出来了"],
    "对齐": ["一下", "方案", "需求", "细节"],
    "确认": ["一下", "没问题", "好了", "收到"],
    "优化": ["一下", "方案", "体验", "细节", "完成"],
    "支持": ["吗", "了", "一下", "三端"],
    "更新": ["了", "一下", "完毕", "日志"],
    "安装": ["好了", "包", "完成了", "一下"],
    "下载": ["链接", "好了", "完了", "地址"],
    "词库": ["同步", "更新", "整理", "备份"],
    "候选": ["字", "词", "栏", "联想"],
    "联想": ["功能", "词", "准确", "体验"],
    "代码": ["已经", "推上去了", "合完了", "看下", "审查"],
    "分支": ["切好了", "合并了", "删掉了", "拉一下"],
    "缓存": ["清一下", "过期了", "刷新了"],
    "代理": ["节点", "规则", "分流", "直连"],
    "服务器": ["重启了", "正常", "挂了", "配置"],
    "容器": ["重启了", "日志", "镜像", "编排"],
    "界面": ["挺好看的", "优化一下", "对齐一下", "样式"],
    "布局": ["挺紧凑的", "优化一下", "调整一下"],
    "体验": ["不错", "好多了", "丝滑", "提升"],
    "细节": ["优化", "打磨", "确认一下", "处理"],
    "方案": ["可行", "不错", "确定了", "调整一下"],
    "逻辑": ["没问题", "理顺了", "改一下", "清晰"],
    "配置": ["好了", "同步了", "文件", "检查一下"],
    "权限": ["给了", "不够", "配置一下", "开了"],
    "日志": ["发我看下", "打出来了", "清空了", "排查"],
    "速度": ["很快", "慢了点", "提升了", "拉满"],
    "状态": ["正常", "更新了", "同步了", "异常"],
    "环境": ["配好了", "切换一下", "测试", "生产"],
    "版本": ["升级了", "回滚", "发布", "最新"],
    "插件": ["装好了", "功能", "升级", "配置"],
    "快捷键": ["冲突了", "改一下", "生效了", "顺手"],
}

entries = defaultdict(dict)  # key -> {val: weight}

def add_entry(k, v, w):
    if not k or not v or k == v:
        return
    if v not in entries[k] or w > entries[k][v]:
        entries[k][v] = w

# 1. Load Tier C: ALL 52,780 single-char Simplified Chinese associations from predict-zhs.tsv
zhs_count = 0
with open(ZHS_TSV, encoding="utf-8") as f:
    for line in f:
        parts = line.rstrip("\r\n").split("\t")
        if len(parts) < 2:
            continue
        k, v = parts[0], parts[1]
        w = float(parts[2]) if len(parts) >= 3 else 100.0
        add_entry(k, v, w)
        zhs_count += 1

# 2. Mine Tier B: High-frequency 2-char & 3-char Chinese compound continuations from rime-ice base.dict.yaml & ext.dict.yaml
CN_ONLY = re.compile(r"^[\u4e00-\u9fff]+$")
mined_candidates = defaultdict(list)  # prefix -> [(suffix, weight)]

for dict_path, min_w in [(BASE_DICT, 150), (EXT_DICT, 500)]:
    with open(dict_path, encoding="utf-8") as f:
        in_body = False
        for line in f:
            line = line.strip()
            if line == "...":
                in_body = True
                continue
            if not in_body or not line or line.startswith("#"):
                continue
            parts = line.split("\t")
            if len(parts) < 3:
                continue
            word = parts[0]
            if not CN_ONLY.match(word):
                continue
            try:
                w = int(parts[2])
            except ValueError:
                continue
            if w < min_w:
                continue
            n = len(word)
            if n == 3:
                mined_candidates[word[:2]].append((word[2:], w))
            elif n == 4:
                mined_candidates[word[:2]].append((word[2:], w))
                if w >= 800:
                    mined_candidates[word[:3]].append((word[3:], w))
            elif n == 5 and w >= 1200:
                mined_candidates[word[:2]].append((word[2:], w))
                mined_candidates[word[:3]].append((word[3:], w))

mined_added = 0
for prefix, pairs in mined_candidates.items():
    # Sort descending by frequency, deduplicate, keep top 6 per multi-char prefix
    pairs.sort(key=lambda x: x[1], reverse=True)
    seen = set()
    kept = 0
    for suf, w in pairs:
        if suf in seen:
            continue
        seen.add(suf)
        add_entry(prefix, suf, float(w))
        mined_added += 1
        kept += 1
        if kept >= 6:
            break

# 3. Apply Tier A: Curated high-frequency conversational & dev chains (highest weights so they rank #1-#6!)
curated_added = 0
for k, vals in CURATED.items():
    base_w = 900000.0
    for idx, v in enumerate(vals):
        add_entry(k, v, base_w - idx * 5000.0)
        curated_added += 1

# Sort each key's continuations descending by weight and keep top 12 per key to keep DB fast & compact
total_rows = 0
with open(OUT_TSV, "w", encoding="utf-8") as out:
    for k in sorted(entries.keys()):
        items = sorted(entries[k].items(), key=lambda x: x[1], reverse=True)[:12]
        for v, w in items:
            out.write(f"{k}\t{v}\t{w:.1f}\n")
            total_rows += 1

print(f"Prepared TSV: keys={len(entries)}, rows={total_rows} (zhs={zhs_count}, mined={mined_added}, curated={curated_added})")

# Compile native Rime::Predict/1.0 predict.db
subprocess.run([BUILDER, OUT_TSV, OUT_DB], check=True)
print(f"Final predict.db size: {os.path.getsize(OUT_DB) / 1048576:.2f} MB")
