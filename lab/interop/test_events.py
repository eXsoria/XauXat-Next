import json
import unittest

from reference import Peer, expect


class Socket:
    def __init__(self, frames):
        self.frames = iter(frames)

    async def send(self, command):
        pass

    async def recv(self):
        return json.dumps(next(self.frames))


class Events(unittest.IsolatedAsyncioTestCase):
    async def test_confirmation_and_connection_in_either_order(self):
        response = dict(corrId="lab", resp=dict(type="sentConfirmation"))
        event = dict(resp=dict(type="contactConnected"))
        for frames in ((response, event), (event, response)):
            peer = Peer(Socket(frames))
            self.assertEqual(await peer.command("dummy"), response["resp"])
            await expect(peer, "contactConnected")
            self.assertTrue(peer.events.empty())


if __name__ == "__main__":
    unittest.main()
