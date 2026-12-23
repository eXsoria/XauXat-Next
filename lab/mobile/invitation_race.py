"""One invitation, two concurrent claimants and one later scan, all synthetic."""
import concurrent.futures
import threading


def reopen(device):
    device.close()
    device.open()
    return device.call("snapshot")


def check_denial(device):
    refused = reopen(device)
    assert refused["phase"] == "invalidated" and refused["revocation_pending"] is True
    assert refused["confirmation_pending"] is False
    assert not (refused["rows"] or refused["name"] or refused["image"] or refused["link"])
    device.call("flush", expect=0)
    device.call("poll", expect=-10)


def discard(device):
    # Cancelling offline must be effective before deleting our own queue.
    assert device.dll.xau_v3_route(device.handle, 0, 0) == 0
    device.call("cancel", expect=0)
    device.call("revoke", expect=-9)
    pending = reopen(device)
    assert pending["phase"] == "invalidated" and pending["revocation_pending"] is True
    device.call("revoke", expect=0)
    done = reopen(device)
    assert done["phase"] == "invalidated" and done["revocation_pending"] is False
    assert not (done["name"] or done["link"] or done["image"] or done["rows"])
    assert done["confirmation_pending"] is False
    device.call("confirm", name="A", expect=-10)
    device.call("flush", expect=0)
    device.call("poll", expect=-10)


def compete(owner, first, second, late, receive, photo, *, accept):
    owner.call("invite")
    link = owner.call("snapshot")["link"]
    assert link
    owner.close()
    profiles = {first: ("B", photo()), second: ("C", photo(white=True))}
    for reader, (name, image) in profiles.items():
        reader.call("join", link=link, name=name, image=image)
        assert reopen(reader)["confirmation_pending"] is True

    start = threading.Barrier(2, timeout=10)

    def claim(reader):
        start.wait()
        return reader.call("flush", expect=(1, -10))

    with concurrent.futures.ThreadPoolExecutor(2) as pool:
        results = list(pool.map(claim, profiles))
    assert sorted(results) == [-10, 1]
    winner, other = (first, second) if results[0] == 1 else (second, first)
    accepted = reopen(winner)
    assert accepted["phase"] == "joining" and accepted["confirmation_pending"] is False
    assert not (accepted["rows"] or accepted["name"] or accepted["image"])
    winner.close()
    check_denial(other)
    discard(other)

    owner.open()
    receive(owner, lambda s: s["phase"] == "consent")
    request = reopen(owner)
    assert request["phase"] == "consent" and not request["link"]
    assert (request["name"], request["image"]) == profiles[winner]
    assert request["rows"] == [] and request["confirmation_pending"] is False
    owner.call("invite", expect=-7)
    owner.call("flush", expect=0)
    if accept:
        assert owner.dll.xau_v3_route(owner.handle, 0, 0) == 0
        owner.call("confirm", name="A", expect=-9)
        assert reopen(owner) == request
        owner.call("confirm", name="A", expect=0)
        assert reopen(owner)["confirmation_pending"] is True
        owner.call("confirm", name="Other", expect=-10)
        owner.call("flush", expect=1)
    else:
        discard(owner)

    # A full link can always be parsed locally. It cannot grant a new
    # sender access, even if a different device saved it before the race.
    late.call("join", link=link, name="D")
    late.call("flush", expect=-10)
    check_denial(late)
    discard(late)
    winner.open()
    if not accept:
        # Refusal is silent. The sender can cancel their own waiting request.
        assert winner.call("snapshot") == accepted
        discard(winner)
        print("OK single-use race, offline refusal, stale scan and four queue deletions")
        return

    receive(winner, lambda s: s["phase"] == "active")
    assert reopen(winner)["name"] == "A"
    assert owner.call("snapshot")["phase"] == "active"
    owner.call("enqueue", text="Teste")
    owner.call("flush", expect=1)
    receive(winner, lambda s: len(s["rows"]) == 1)
    winner.call("flush", expect=1)
    receive(owner, lambda s: s["rows"][0]["state"] == 6)
    for device, state in ((owner, 6), (winner, 0)):
        active = reopen(device)
        assert active["phase"] == "active" and not active["link"]
        assert device.rows() == [("Teste", state)]
        device.call("flush", expect=0)
    for device in (other, late):
        rejected = reopen(device)
        assert rejected["phase"] == "invalidated" and not rejected["rows"]
    assert (owner.call("snapshot")["name"], owner.call("snapshot")["image"]) == profiles[winner]
    print("OK single-use race, explicit consent, stale scan, one profile and one receipt")
