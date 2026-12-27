// Doctor AI voice dictation (doctor-ai.js): the microphone's samples to the page in blocks of 2048. Runs on the audio
// thread, so recording never stutters while the page works.
class DaiCapture extends AudioWorkletProcessor {
    constructor() {
        super();
        this.buf = new Float32Array(2048);
        this.n = 0;
    }

    process(inputs) {
        const ch = inputs[0] && inputs[0][0];
        if (ch) {
            for (let i = 0; i < ch.length; i++) {
                this.buf[this.n++] = ch[i];
                if (this.n === this.buf.length) {
                    this.port.postMessage(this.buf.slice(0));
                    this.n = 0;
                }
            }
        }
        return true;
    }
}

registerProcessor('dai-capture', DaiCapture);
