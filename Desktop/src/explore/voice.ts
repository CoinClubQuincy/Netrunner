/**
 * Read-aloud for Explore Mode, in keeping with NetRunner's voice-first design.
 *
 * Only on-device voices are used (`localService`), so narration never sends text to an online
 * speech service. If the system has no local voice, narration reports that instead of falling
 * back to a network voice. Nothing is spoken unless the user presses Read aloud.
 */

export function localVoice(): SpeechSynthesisVoice | undefined {
  if (typeof window === "undefined" || !("speechSynthesis" in window)) return undefined;
  const voices = window.speechSynthesis.getVoices().filter((v) => v.localService);
  const lang = navigator.language?.slice(0, 2) ?? "en";
  return voices.find((v) => v.lang.startsWith(lang) && v.default) ?? voices.find((v) => v.lang.startsWith(lang)) ?? voices[0];
}

/** Speaks the text; returns false when no on-device voice is available. */
export function speak(text: string, onEnd?: () => void): boolean {
  const voice = localVoice();
  if (!voice) return false;
  window.speechSynthesis.cancel();
  const u = new SpeechSynthesisUtterance(text);
  u.voice = voice;
  u.rate = 1;
  if (onEnd) {
    u.onend = onEnd;
    u.onerror = onEnd;
  }
  window.speechSynthesis.speak(u);
  return true;
}

export function stopSpeaking(): void {
  if (typeof window !== "undefined" && "speechSynthesis" in window) window.speechSynthesis.cancel();
}
