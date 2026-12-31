namespace WeSnap.Services;

/// <summary>
/// Flat open-addressed hash-table GIF89a LZW encoder and bounds-checked LZW decoder.
/// </summary>
internal static class GifLzwCodec
{
    internal static byte[] Encode(byte[] indices, int count, int minCodeSize = 8)
    {
        var outList = new List<byte>(Math.Max(64, count / 3));
        outList.Add((byte)minCodeSize);

        int clearCode = 1 << minCodeSize;
        int eoiCode = clearCode + 1;
        int nextCode = eoiCode + 1;
        int codeSize = minCodeSize + 1;
        int maxCode = (1 << codeSize) - 1;

        const int tableSize = 8192;
        const int tableMask = tableSize - 1;
        var keys = new int[tableSize];
        Array.Fill(keys, -1);
        var vals = new short[tableSize];

        uint bitBuf = 0;
        int bitCount = 0;
        var subBlock = new byte[256];
        int subLen = 0;

        void FlushSub()
        {
            if (subLen > 0)
            {
                outList.Add((byte)subLen);
                for (int k = 0; k < subLen; k++) outList.Add(subBlock[k]);
                subLen = 0;
            }
        }

        void Emit(int code)
        {
            bitBuf |= (uint)code << bitCount;
            bitCount += codeSize;
            while (bitCount >= 8)
            {
                subBlock[subLen++] = (byte)(bitBuf & 0xFF);
                if (subLen == 255) FlushSub();
                bitBuf >>= 8;
                bitCount -= 8;
            }
        }

        Emit(clearCode);
        if (count > 0)
        {
            int prefix = indices[0];
            for (int i = 1; i < count; i++)
            {
                int suffix = indices[i];
                int key = (prefix << 8) | suffix;
                int slot = (int)(((uint)key * 2654435761U) >> 19) & tableMask;
                int found = -1;
                while (true)
                {
                    int k = keys[slot];
                    if (k == key) { found = vals[slot]; break; }
                    if (k == -1) break;
                    slot = (slot + 1) & tableMask;
                }
                if (found != -1)
                {
                    prefix = found;
                }
                else
                {
                    Emit(prefix);
                    if (nextCode < 4096)
                    {
                        keys[slot] = key;
                        vals[slot] = (short)nextCode;
                        nextCode++;
                        if (nextCode > maxCode + 1 && codeSize < 12)
                        {
                            codeSize++;
                            maxCode = (1 << codeSize) - 1;
                        }
                    }
                    else
                    {
                        Emit(clearCode);
                        Array.Fill(keys, -1);
                        nextCode = eoiCode + 1;
                        codeSize = minCodeSize + 1;
                        maxCode = (1 << codeSize) - 1;
                    }
                    prefix = suffix;
                }
            }
            Emit(prefix);
            // If adding the decoder's implicit table entry for the final code crosses a power-of-2 boundary,
            // standard GIF decoders increment codeSize before reading eoiCode.
            if (nextCode == maxCode + 1 && codeSize < 12)
            {
                codeSize++;
            }
        }
        Emit(eoiCode);
        if (bitCount > 0) subBlock[subLen++] = (byte)(bitBuf & 0xFF);
        FlushSub();
        outList.Add(0);
        return outList.ToArray();
    }

    internal static byte[] Decode(byte[] buffer, int startOffset, int byteCount, int expectedPixels)
    {
        if (expectedPixels <= 0) return Array.Empty<byte>();
        var output = new byte[expectedPixels];
        if (buffer == null || startOffset < 0 || byteCount < 2 || startOffset + byteCount > buffer.Length)
            return output;

        int minCodeSize = buffer[startOffset];
        if (minCodeSize < 2 || minCodeSize > 8) return output;

        int clearCode = 1 << minCodeSize;
        int eoiCode = clearCode + 1;

        var prefix = new short[4096];
        var suffix = new byte[4096];
        var stack = new byte[4096];
        for (int i = 0; i < clearCode; i++) suffix[i] = (byte)i;

        int codeSize = minCodeSize + 1;
        int nextCode = eoiCode + 1;
        int oldCode = -1;
        byte firstChar = 0;

        int pos = startOffset + 1;
        int end = startOffset + byteCount;
        int subRem = 0;
        uint bitBuf = 0;
        int bitCount = 0;
        int outPos = 0;

        int ReadCode()
        {
            while (bitCount < codeSize)
            {
                if (subRem == 0)
                {
                    if (pos >= end) return -1;
                    subRem = buffer[pos++];
                    if (subRem == 0) return -1;
                }
                if (pos >= end) return -1;
                bitBuf |= (uint)buffer[pos++] << bitCount;
                subRem--;
                bitCount += 8;
            }
            int code = (int)(bitBuf & ((1U << codeSize) - 1));
            bitBuf >>= codeSize;
            bitCount -= codeSize;
            return code;
        }

        while (outPos < expectedPixels)
        {
            int code = ReadCode();
            if (code < 0 || code == eoiCode) break;
            if (code == clearCode)
            {
                codeSize = minCodeSize + 1;
                nextCode = eoiCode + 1;
                oldCode = -1;
                continue;
            }
            if (code > nextCode || code >= 4096) break;

            if (oldCode == -1)
            {
                if (code < clearCode)
                {
                    byte b = (byte)code;
                    output[outPos++] = b;
                    firstChar = b;
                    oldCode = code;
                }
                continue;
            }

            int inCode = code;
            int sp = 0;
            if (code == nextCode)
            {
                stack[sp++] = firstChar;
                inCode = oldCode;
            }
            while (inCode >= clearCode && sp < 4095)
            {
                stack[sp++] = suffix[inCode];
                inCode = prefix[inCode];
            }
            if (inCode >= 0 && inCode < clearCode)
            {
                firstChar = suffix[inCode];
                stack[sp++] = firstChar;
            }
            while (sp > 0 && outPos < expectedPixels)
            {
                output[outPos++] = stack[--sp];
            }
            if (nextCode < 4096)
            {
                prefix[nextCode] = (short)oldCode;
                suffix[nextCode] = firstChar;
                nextCode++;
                if (nextCode == (1 << codeSize) && codeSize < 12) codeSize++;
            }
            oldCode = code;
        }
        return output;
    }
}
