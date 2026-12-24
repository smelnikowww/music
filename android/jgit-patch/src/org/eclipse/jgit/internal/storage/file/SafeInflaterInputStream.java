/*
 * Android compatibility fix for JGit.
 *
 * Android's java.util.zip.InflaterInputStream.close() unconditionally calls
 * Inflater.end(), even when the Inflater was supplied by the caller. JGit
 * returns those inflaters to its shared InflaterCache and later tries to reuse
 * them, which fails with "Inflater has been closed".
 *
 * This stream closes only the underlying input stream and leaves the shared
 * Inflater lifecycle to JGit's InflaterCache.
 */
package org.eclipse.jgit.internal.storage.file;

import java.io.IOException;
import java.io.InputStream;
import java.util.zip.Inflater;
import java.util.zip.InflaterInputStream;

class SafeInflaterInputStream extends InflaterInputStream {
	private boolean safeClosed;

	SafeInflaterInputStream(InputStream in, Inflater inf) {
		super(in, inf);
	}

	SafeInflaterInputStream(InputStream in, Inflater inf, int size) {
		super(in, inf, size);
	}

	@Override
	public void close() throws IOException {
		if (!safeClosed) {
			safeClosed = true;
			if (in != null)
				in.close();
		}
	}
}
