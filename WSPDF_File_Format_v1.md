# WSPDF File Format v1
*version 1*

WSPDF (`.wspdf`) is a binary container for one PDF encrypted with AES-256-GCM. An 88-byte header comes first, followed by a 60-byte encrypted content key block and the encrypted PDF data.

## Cryptographic Algorithms
- Encryption (KEK/CEK)
    - AES
        - Key length: 256bit
        - Mode: GCM
- Hash
    - SHA-256
- HMAC
    - SHA-256
- Key Derivation
    - PBKDF2
        - SHA-256
        - Iterations 600,000
- Random number
    - Symmetric Key: Swift CryptoKit SymmetricKey(size: .bits256)
    - Salt: Swift CryptoKit SymmetricKey(size: .bits128)

## File layout

Byte offsets start at `0`. In the table, `N` is the original PDF size in bytes. The PDF ciphertext also occupies `N` bytes.

| Offset | Size (bytes) | Contents |
| ---: | ---: | --- |
| 0 | 88 | Header |
| 88 | 12 | Content key nonce |
| 100 | 32 | Content encryption key (CEK) ciphertext |
| 132 | 16 | Content key authentication tag |
| 148 | 12 | PDF nonce |
| 160 | `N` | PDF ciphertext |
| `160 + N` | 16 | PDF authentication tag |

The total file size is **`N + 176` bytes**. The allowed value of `N` ranges from 5 bytes through 256 MiB, inclusive. The original PDF starts with the ASCII bytes `%PDF-`.

## Header

Multibyte integers are unsigned and big-endian. UUID fields use their 16-byte binary representation.

| Offset | Size (bytes) | Field | Value or meaning |
| ---: | ---: | --- | --- |
| 0 | 8 | Magic number | `57 53 50 44 46 00 00 00` (ASCII `WSPDF` followed by three zero bytes) |
| 8 | 2 | Format version | `1` |
| 10 | 2 | Header size | `88` |
| 12 | 1 | Cipher suite | `1` (AES-256-GCM) |
| 13 | 1 | Purpose | `1` (PDF) |
| 14 | 2 | Flags | `0` |
| 16 | 16 | Cryptographic library ID | `cryptoLibraryID` (UUID) |
| 32 | 16 | Key ID | `keyID` (UUID of the key that encrypts the CEK) |
| 48 | 16 | File ID | `fileID` (UUID) |
| 64 | 16 | Content ID | `contentID` (a new UUID for each encryption) |
| 80 | 8 | PDF ciphertext size | `N` (ciphertext length, excluding the PDF nonce and tag) |

## Additional authenticated data (AAD)

### Content key

The key encryption key (KEK) encrypts the 256-bit content encryption key (CEK). The AAD consists of these byte sequences concatenated in order.

1. The UTF-8 bytes of `WebSnapshotCrypto/CEK/v1/AES-256-GCM`
2. `cryptoLibraryID` (16 bytes)
3. `keyID` (16 bytes)
4. `fileID` (16 bytes)
5. `contentID` (16 bytes)
6. The purpose value `0x01` (1 byte)

### PDF

The CEK encrypts the PDF. The AAD is the **first 148 bytes** of the file (offsets `0`–`147`), comprising the 88-byte header and the 60-byte encrypted content key block. The header is readable in plaintext. Verifying the PDF authentication tag authenticates the header.