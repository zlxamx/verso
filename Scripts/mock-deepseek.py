#!/usr/bin/env python3
"""本地模拟 DeepSeek 的 /chat/completions（正文 SSE 流式；stream=false 时回普通 JSON），只给 make smoke-translate 用，不访问真实接口。
每段译文 = 「〔译〕」+ 原文去掉标签后的前 40 个字符；按小块分片推送，块之间停 20ms，模拟逐字生成。"""
import json, re, sys, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        user = body['messages'][-1]['content']
        items = json.loads(user.split('需要翻译的段落：', 1)[1])
        out = {'translations': []}
        for it in items:
            # 保留 a[data-i]/strong 等标签结构不变，只改文字，这样能走「标签对得上」的还原路径
            out['translations'].append({'id': it['id'], 'text': re.sub(r'>([^<]{0,40})[^<]*<', r'>〔译〕\1<', '<x>' + it['text'] + '</x>')[3:-4]})
        content = json.dumps(out, ensure_ascii=False)
        if not body.get('stream'):
            # 列表标题批量翻译走非流式 JSON
            data = json.dumps({'choices': [{'message': {'content': content}}], 'usage': {'prompt_tokens': 50, 'completion_tokens': 60}}, ensure_ascii=False).encode()
            self.send_response(200)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Content-Length', str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream; charset=utf-8')
        self.end_headers()
        time.sleep(0.4)  # 模拟首字延迟
        for i in range(0, len(content), 24):
            chunk = {'choices': [{'delta': {'content': content[i:i + 24]}}]}
            self.wfile.write(f'data: {json.dumps(chunk, ensure_ascii=False)}\n\n'.encode())
            self.wfile.flush()
            time.sleep(0.02)
        self.wfile.write(b'data: {"choices":[],"usage":{"prompt_tokens":100,"completion_tokens":200}}\n\ndata: [DONE]\n\n')

ThreadingHTTPServer(('127.0.0.1', int(sys.argv[1]) if len(sys.argv) > 1 else 8765), H).serve_forever()
