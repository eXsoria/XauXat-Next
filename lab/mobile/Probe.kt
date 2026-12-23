package lab.nextm0

import java.util.concurrent.CompletableFuture

private object Bridge {
    external fun invoke(op: Long, session: Long, ticket: Long): Long
}

enum class Command { OPEN, PING, POLL, CANCEL, CLOSE }
enum class Failure { INVALID, CLOSED, BUSY, ABSENT, UNAVAILABLE }
class Rejected(val code: Failure) : Exception(code.name)
data class Pong(val ticket: Long)

internal fun call(op: Command, id: Long = 0, ticket: Long = 0): Long {
    val result = Bridge.invoke(op.ordinal + 1L, id, ticket)
    if (result < 0) throw Rejected(Failure.values()[(-result - 1).toInt()])
    return result
}

internal fun event(id: Long) = call(Command.POLL, id).takeIf { it > 0 }?.let(::Pong)

internal fun closeAndCheck(id: Long) {
    call(Command.CLOSE, id)
    try {
        event(id)
        error("stale handle")
    } catch (e: Rejected) { check(e.code == Failure.CLOSED) }
}

private fun cycle() {
    val id = call(Command.OPEN)
    try {
        call(Command.PING, id, 11)
        try {
            call(Command.PING, id, 11)
            error("duplicate")
        } catch (e: Rejected) { check(e.code == Failure.INVALID) }
        call(Command.CANCEL, id, 11)
        call(Command.PING, id, 12)
        check(event(id) == Pong(12) && event(id) == null)
    } finally { closeAndCheck(id) }
}

fun probe(): CompletableFuture<Void> = CompletableFuture.allOf(
    *Array(4) { CompletableFuture.runAsync { repeat(32) { cycle() } } }
)

fun main(args: Array<String>) {
    System.load(args.single())
    probe().get() // CLI only. UI integrations observe the future asynchronously.
    println("kotlin-session-ok")
}
