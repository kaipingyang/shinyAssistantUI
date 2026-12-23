#!/usr/bin/env python3
"""TCP proxy for verify_viewer_restore.R (0.5.9.9010).

Plays the Workbench proxy seen on 2026-12-23: once <freeze_file> exists, nothing
the browser sends on an open WebSocket reaches the app any more (not even the
close frame), and the server side stays open when the browser side closes, so
the Shiny app never sees its WebSocket close and the session stays alive. Plain
HTTP requests (such as the page's unload beacon) are forwarded as usual.

  python3 hold_close_proxy.py <listen_port> <target_port> <freeze_file>

Standard library only. Runs until killed.
"""
import asyncio
import os
import sys

held = []  # server-side writers kept open after their browser side closed


async def pipe(reader, writer, close_at_end, frozen=None):
    try:
        while True:
            data = await reader.read(65536)
            if not data:
                break
            if frozen is not None and frozen(data):
                continue
            writer.write(data)
            await writer.drain()
    except (ConnectionError, asyncio.CancelledError):
        pass
    if close_at_end:
        try:
            writer.close()
        except Exception:
            pass


async def handle(client_reader, client_writer, target_port, freeze_file):
    try:
        server_reader, server_writer = await asyncio.open_connection("127.0.0.1", target_port)
    except OSError:
        client_writer.close()
        return
    state = {"first": True, "ws": False}

    def frozen(data):
        if state["first"]:
            state["first"] = False
            state["ws"] = b"upgrade: websocket" in data[:4096].lower()
        return state["ws"] and os.path.exists(freeze_file)

    down = asyncio.ensure_future(pipe(server_reader, client_writer, True))
    await pipe(client_reader, server_writer, False, frozen)
    if state["ws"] and os.path.exists(freeze_file):
        held.append(server_writer)    # no close reaches the app
    else:
        try:
            server_writer.close()
        except Exception:
            pass
    down.cancel()


async def main(listen_port, target_port, freeze_file):
    server = await asyncio.start_server(
        lambda r, w: handle(r, w, target_port, freeze_file), "127.0.0.1", listen_port)
    async with server:
        await server.serve_forever()


if __name__ == "__main__":
    asyncio.run(main(int(sys.argv[1]), int(sys.argv[2]), sys.argv[3]))
