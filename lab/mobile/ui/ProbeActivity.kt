package lab.nextm0

import android.app.Activity
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.widget.Button
import java.io.File
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/** Emulator-only session fixture. No network permissions, profiles or messages. */
class ProbeActivity : Activity() {
    // One executor for the process, including any activity recreations.
    private companion object {
        val worker = Executors.newSingleThreadExecutor()
    }
    private val main = Handler(Looper.getMainLooper())
    private lateinit var button: Button
    private var active: Long? = null
    private var paused = false
    private var generation = 0

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        button = Button(this)
        setContentView(button)
    }

    private fun report(state: String) {
        check(Looper.myLooper() == Looper.getMainLooper())
        button.text = state
        worker.execute {
            val next = File(filesDir, "next")
            next.writeText(state)
            check(next.renameTo(File(filesDir, "state")))
        }
    }

    override fun onStart() {
        super.onStart()
        val run = ++generation
        worker.execute {
            check(Looper.myLooper() != Looper.getMainLooper())
            System.loadLibrary("xauxat_api")
            probe().get(15, TimeUnit.SECONDS)
            val id = call(Command.OPEN)
            val turn = CompletableFuture<Boolean>()
            try {
                call(Command.PING, id, 42)
                // The worker cannot make progress until the actual UI
                // dispatcher has run the listener with this session open.
                main.post {
                    if (run != generation) {
                        turn.complete(false)
                    } else {
                        button.setOnClickListener {
                            check(Looper.myLooper() == Looper.getMainLooper())
                            turn.complete(true)
                        }
                        button.performClick()
                    }
                }
                if (!turn.get(10, TimeUnit.SECONDS)) {
                    // onStop won the race before the main queue ran.
                    // This is an ordinary lifecycle transition.
                    closeAndCheck(id)
                    return@execute
                }
                check(event(id) == Pong(42) && event(id) == null)
                call(Command.PING, id, 43)
            } catch (e: Throwable) {
                closeAndCheck(id)
                throw e
            }
            main.post {
                button.setOnClickListener(null)
                if (run == generation) {
                    active = id
                    report(if (paused) "resumed" else "ready")
                } else {
                    worker.execute { closeAndCheck(id) }
                }
            }
        }
    }

    override fun onStop() {
        ++generation
        val id = active
        active = null
        if (id != null) {
            worker.execute {
                closeAndCheck(id)
                main.post {
                    paused = true
                    report("paused")
                }
            }
        }
        super.onStop()
    }
}
