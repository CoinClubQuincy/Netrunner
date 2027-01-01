# N4 call measurement

The harness in `Tools/StellaCallSession.swift` records how long an answer takes and can cover a ten-minute locked call.

This Linux machine cannot lock a phone or place that call. The harness report is a fixture. It is not a device measurement.

A real number needs the phone: start a call, lock the phone, keep the call going for ten minutes, and record each answer delay. If the measured delay is too slow, stop and compare options before drawing call screens.
