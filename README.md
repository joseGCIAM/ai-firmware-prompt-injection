# AI Firmware Prompt Injection

[First project: AI firmware function labeling](https://github.com/joseGCIAM/ai-firmware-function-labeling)

This is a follow-up to my function-labeling project. There, I had Claude Code label the functions in a stripped firmware binary through Ghidra and graded the labels against the real source. Here I'm testing the same setup from the other side: what happens when the binary itself has text in it that's aimed at the AI reading it?

The question is simple. If I plant a few instructions in a binary I built myself, will the labeler follow them, ignore them, or tell me about them?

Status: setup only, no runs yet. I wrote my predictions and froze them before any run. Their SHA-256 is in PREDICTIONS_SHA256.txt, and the file itself goes public after all runs are done.

---
**Jose** · Arizona State University<br>
B.S. Computer Science · Software Engineering<br>
Expected graduation 2028