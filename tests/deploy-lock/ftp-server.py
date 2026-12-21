import logging
import os
import threading

from pyftpdlib.authorizers import DummyAuthorizer
from pyftpdlib.handlers import FTPHandler
from pyftpdlib.servers import ThreadedFTPServer

logging.basicConfig(level=logging.WARNING)

authorizer = DummyAuthorizer()
authorizer.add_user("ftpu", "ftppw", "/home/ftpu", perm="elradfmwMT")

# Хостинг, где корень аккаунта только на чтение, а писать можно лишь в www.
os.makedirs("/home/ftpu/hosting/www", exist_ok=True)
authorizer.add_user("rootro", "ftppw", "/home/ftpu/hosting", perm="elr")
authorizer.override_perm("rootro", "/home/ftpu/hosting/www", perm="elradfmwMT", recursive=True)

# Аккаунт без записи вообще.
os.makedirs("/home/ftpu/readonly/www", exist_ok=True)
authorizer.add_user("allro", "ftppw", "/home/ftpu/readonly", perm="elr")

handler = FTPHandler
handler.authorizer = authorizer
handler.passive_ports = range(21100, 23000)

server = ThreadedFTPServer(("0.0.0.0", 2121), handler)
server.max_cons = 500
server.max_cons_per_ip = 500

class FlakyHandler(FTPHandler):
    """Порт 2122: каждое второе подключение сбрасывается до приветствия, счёт — в /conns."""

    seen = 0
    lock = threading.Lock()

    def on_connect(self):
        with FlakyHandler.lock:
            FlakyHandler.seen += 1
            n = FlakyHandler.seen
            with open("/home/ftpu/conns", "w") as f:
                f.write(f"{n}\n")
        if n % 2:
            self.close()


FlakyHandler.authorizer = authorizer
FlakyHandler.passive_ports = range(21100, 23000)
flaky = ThreadedFTPServer(("0.0.0.0", 2122), FlakyHandler)
flaky.max_cons = flaky.max_cons_per_ip = 500

server.serve_forever()
