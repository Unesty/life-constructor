// harness-only: the 7 buffer-wrapper gl* that dasOpenGL.main.cpp's desktop
// stub block covers on desktop, excluded there for GLES3 hosts; on the real
// device libGLESv3 provides them. The harness never executes them.
extern "C" {
void glBufferData(unsigned, long, const void *, unsigned) {}
void glBufferSubData(unsigned, long, long, const void *) {}
void glCopyBufferSubData(unsigned, unsigned, long, long, long) {}
void glBindBufferRange(unsigned, unsigned, unsigned, long, long) {}
void glFlushMappedBufferRange(unsigned, long, long) {}
void *glMapBufferRange(unsigned, long, long, unsigned) { return nullptr; }
void glGetBooleanv(unsigned, unsigned char *) {}
}
