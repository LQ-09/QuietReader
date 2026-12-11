import http.server, json, pathlib, sys
class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        assert self.headers.get('Authorization') == 'Bearer mock-key'
        assert 'max_tokens' not in body
        if body['model'] == 'redirect':
            self.send_response(307); self.send_header('Location', '/unexpected'); self.end_headers(); return
        if body['model'] == 'error':
            self.send_response(400); self.end_headers()
            self.wfile.write(b'{"error":{"message":"Unsupported fixture parameter"}}'); return
        if self.path == '/unexpected': raise AssertionError('Redirect followed')
        self.send_response(200); self.send_header('Content-Type', 'text/event-stream'); self.end_headers()
        responses = self.path.endswith('/responses')
        for text in ['Hello ', 'reader.']:
            event = {'type':'response.output_text.delta','delta':text} if responses else {'choices':[{'delta':{'content':text}}]}
            self.wfile.write(('data: '+json.dumps(event)+'\n\n').encode()); self.wfile.flush()
        if body['model'] == 'disconnect': return
        final = json.dumps({'type':'response.completed','response':{'usage':{'input_tokens':7,'output_tokens':3}}}) if responses else '[DONE]'
        self.wfile.write(('data: '+final+'\n\n').encode())
server=http.server.ThreadingHTTPServer(('127.0.0.1',0),Handler)
pathlib.Path(sys.argv[1]).write_text(str(server.server_port))
server.serve_forever()
