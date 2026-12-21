package lab.nextm0

import java.util.concurrent.Executors

private object Bridge {
    external fun invoke(op: Long, session: Long, ticket: Long): Long
}

enum class Command { OPEN, PING, POLL, CANCEL, CLOSE }
enum class Failure { INVALID, CLOSED, BUSY, ABSENT, UNAVAILABLE }
class Rejected(val code: Failure) : Exception(code.name)
data class Pong(val ticket: Long)

private fun call(op: Command, id: Long = 0, ticket: Long = 0): Long {
    val result = Bridge.invoke(op.ordinal + 1L, id, ticket)
    if (result < 0) throw Rejected(Failure.values()[(-result - 1).toInt()])
    return result
}

private fun event(id: Long) = call(Command.POLL, id).takeIf { it > 0 }?.let(::Pong)

fun main(args: Array<String>) {
    System.load(args.single())
    val executor = Executors.newSingleThreadExecutor()
    try {
        executor.submit {
            val id = call(Command.OPEN)
            call(Command.PING, id, 11)
            call(Command.CANCEL, id, 11)
            call(Command.PING, id, 12)
            check(event(id) == Pong(12) && event(id) == null)
            call(Command.CLOSE, id)
            try {
                event(id)
                error("stale handle")
            } catch (e: Rejected) { check(e.code == Failure.CLOSED) }
        }.get()
    } finally { executor.shutdown() }
    println("kotlin-session-ok")
}
