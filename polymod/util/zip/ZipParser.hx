package polymod.util.zip;

#if sys
import haxe.Constraints.IMap;
import haxe.EnumFlags;
import haxe.ds.StringMap;
import haxe.io.Bytes;
import polymod.util.InsensitiveMap;
import sys.io.File;
import sys.io.FileInput;

/**
 * Parses the Central Directory Headers of a ZIP file on the file system.
 * This allows individual files to be directly accessed without having to
 * decompress the entire ZIP file.
 *
 * Only compatible with `sys` targets with native file system access.
 */
@:nullSafety
class ZipParser
{
  /**
   * The file system path to the ZIP file.
   */
  public var fileName:String;

  /**
   * A handle to the ZIP file for direct reading.
   */
  private var fileHandle:Null<FileInput> = null;

  /**
   * Enable this to hold onto the file handle for as long as the ZIP parser is in use.
   * Disable this to re-open the file handle every time you want to access the ZIP contents.
   */
  public var persistFileHandle(default, set):Bool = false;

  function set_persistFileHandle(value:Bool):Bool {
    this.persistFileHandle = value;

    if (persistFileHandle)
    {
      // Establish a persistent file handle if it isn't already there.
      buildFileHandle();
    }
    else
    {
      // Destroy a persistent file handle if it is already there.
      cleanupFileHandle();
    }

    return value;
  }

  /**
   * The end-of-central-directory record, as parsed from the end of the ZIP file.
   */
  public var endOfCentralDirectoryRecord:Null<EndOfCentralDirectoryRecord> = null;

  /**
   * The central directory records, as parsed from the central directory.
   * These contain metadata about each file in the archive.
   */
  public var centralDirectoryRecords:IMap<String, CentralDirectoryFileHeader> = new Map<String, CentralDirectoryFileHeader>();

  public function new(fileName:String)
  {
    this.fileName = fileName;

    findEndOfCentralDirectoryRecord();
    getAllCentralDirectoryHeaders();
  }

  /**
   * Locate the end-of-central-directory record in the ZIP file.
   */
  function findEndOfCentralDirectoryRecord():Void
  {
    buildFileHandle();
    if (fileHandle == null) throw 'Failed to read ZIP file!';

    // Look for the record at the end of the file.
    fileHandle.seek(0, SeekEnd);

    // Grab the tail of the ZIP, capped at 65,536 bytes. The signature must be in here.
    // This fixes an issue where corrupt zips would cause the app to read the whole file.
    var fileSize:Int = fileHandle.tell();
    var tailSize:Int = Std.int(Math.min(fileSize, EndOfCentralDirectoryRecord.MAX_SIZE));
    var tailStart:Int = fileSize - tailSize;
    fileHandle.seek(tailStart, SeekBegin);
    var tail:Bytes = fileHandle.read(tailSize);

    // keep sliding backwards until we find a signature match (dunno if this is the best way to do this, but it works)
    var recordPos:Int = tailSize - EndOfCentralDirectoryRecord.MIN_SIZE;
    var isAtRecord:Bool = tail.getInt32(recordPos) == EndOfCentralDirectoryRecord.SIGNATURE;
    while (recordPos >= 0 && !isAtRecord)
    {
      recordPos--;
      isAtRecord = tail.getInt32(recordPos) == EndOfCentralDirectoryRecord.SIGNATURE;
    }

    if (recordPos < 0) throw 'No end-of-central-directory record found, the file is incomplete or not a ZIP file.';

    fileHandle.seek(tailStart + recordPos, SeekBegin);
    this.endOfCentralDirectoryRecord = new EndOfCentralDirectoryRecord(fileHandle);

    cleanupFileHandle();
  }

  /**
   * Read all the central directory headers from the ZIP file.
   * This can be used to get metadata about each file in the archive.
   */
  function getAllCentralDirectoryHeaders():Void
  {
    buildFileHandle();
    if (fileHandle == null) throw 'Failed to read ZIP file!';

    this.centralDirectoryRecords = (PolymodConfig.caseInsensitiveZipLoading ?? true) ? new InsensitiveMap() : new StringMap();

    if (endOfCentralDirectoryRecord == null) {
      Polymod.debug('Cannot read file headers in ZIP, no directory header found.');
      return;
    }

    fileHandle.seek(this.endOfCentralDirectoryRecord.cdrOffset, SeekBegin);
    for (_ in 0...this.endOfCentralDirectoryRecord.cdrsTotal)
    {
      var cdh = new CentralDirectoryFileHeader(fileHandle);
      this.centralDirectoryRecords.set(cdh.fileName, cdh);
    }

    cleanupFileHandle();
  }

  /**
   * Read the central directory header for a specific file, and generate a LocalFileHeader.
   * This opens a new file handle to the ZIP file independent of `persistFileHandle`,
   * so make sure to close it with `LocalFileHeader.closeFileHandle()` when done using it.
   *
   * @param localFileName A filename relative to the root of the ZIP file.
   * @return A LocalFileHeader for the specified file, or `null` if the file was not found.
   */
  public function getLocalFileHeaderOf(localFileName:String):Null<LocalFileHeader>
  {
    if (!isValid()) throw 'Failed to read ZIP file!';

    var cdfh = centralDirectoryRecords.get(localFileName);
    if (cdfh == null)
    {
      Polymod.warning(ASSET_MISSING_FILE, 'The file $localFileName was not found in the zip: $fileName');
      return null;
    }

    // This will always open a new handle, since it may be accessed by a different thread.
    var localFileHandle:FileInput = File.read(this.fileName);
    localFileHandle.seek(cdfh.localFileHeaderOffset, SeekBegin);
    var lfh = new LocalFileHeader(localFileHandle);
    if (!lfh.isValid())
    {
      Polymod.warning(ASSET_MISSING_FILE, 'Could not parse entry for $localFileName, it might be corrupted.');

      return null;
    }

    lfh.dataOffset = localFileHandle.tell();

    // Headers with this flag have its relevant data set to zero.
    // We populate it with the data from the central directory header instead.
    // Ideally, we would get it from the data descriptor, but this is way easier.
    if (lfh.generalPurposeBitFlag.has(DATA_DESCRIPTOR))
    {
      lfh.crc32code = cdfh.crc32code.sub(0, lfh.crc32code.length);
      lfh.compressedSize = cdfh.compressedSize;
      lfh.uncompressedSize = cdfh.uncompressedSize;
    }

    return lfh;
  }

  /**
   * Check if this Zip Parser is still valid.
   * It may become invalid if the target file no longer exists.
   *
   * @return Whether this Zip Parser is still valid.
   */
  public inline function isValid():Bool {
    return sys.FileSystem.exists(fileName);
  }

  function buildFileHandle() {
    if (fileHandle != null) return;
    if (!isValid()) throw 'Invalid ZIP file: $fileName';
    fileHandle = File.read(this.fileName);
  }

  function cleanupFileHandle() {
    if (!persistFileHandle && fileHandle != null) {
      // If any other references to the file handle exist, it won't close.
      // Otherwise, it'll close on its own.
      // fileHandle.close()

      fileHandle = null;
    }
  }
}

enum CompressionMethod
{
  NONE;
  DEFLATE;
}

/**
 * The flags in the general purpose bit field of a ZIP file header.
 * See section 4.4.4 of the ZIP file format specification for details.
 *
 * Note that not all of them are included since they are not relevant to this implementation.
 */
enum GeneralPurposeFlags
{
  ENCRYPTED;
  /**
   * Bit used for IMPLODE, DEFLATE, and LZMA compression methods.
   * Check the specification for details on how this bit is used for each compression method.
   */
  COMPRESSION_OPTION_1;
  /**
   * Bit used for IMPLODE, DEFLATE, and LZMA compression methods.
   * Check the specification for details on how this bit is used for each compression method.
   */
  COMPRESSION_OPTION_2;
  /**
   * If this bit is set, the fields CRC-32, compressed size and uncompressed size
   * are set to zero in the data descriptor immediately following the compressed data.
   */
  DATA_DESCRIPTOR;
}

/**
 * Common functionality for all ZIP headers.
 */
@:nullSafety
private class Header
{
  /**
   * A handle to the ZIP file for direct reading.
   */
  private var fileInput:Null<FileInput> = null;

  /**
   * The header's 4-byte signature.
   */
  public var signature:Bytes = Bytes.alloc(0);

  /**
   * A temporary buffer to read chunks of bytes into.
   */
  private var tmpBuffer:Bytes = Bytes.alloc(0);

  /**
   * Reads a chunk of bytes of the specified length from the file,
   * then advances the file pointer.
   *
   * @param count The number of bytes to read.
   * @return A Bytes object containing the read bytes.
   */
  private function getBytesFromFile(count:Int)
  {
    if (count == 0) return Bytes.alloc(0);

    if (fileInput == null) {
      Polymod.debug('Read no bytes due to invalid file handle (0 < $count)');
      return Bytes.alloc(0);
    }

    tmpBuffer = Bytes.alloc(count);

    var bytesRead = fileInput.readBytes(tmpBuffer, 0, count);
    if (bytesRead != count)
    {
      Polymod.debug('Read fewer bytes than requested ($bytesRead < $count)');
    }
    return tmpBuffer;
  }

  /**
   * Parses a `lastModifiedDate` and `lastModifiedTime`, in MSDOS date format,
   * into a Haxe `Date` object.
   *
   * @param lastModifiedTime
   * @param lastModifiedDate
   * @return A `Date` object representing the parsed date.
   */
  function parseMSDOSDate(lastModifiedTime:Bytes, lastModifiedDate:Bytes)
  {
    var timeNum:Int = lastModifiedTime.getUInt16(0);
    var bits_0to4 = timeNum & 0x1F;
    var bits_5to10 = (timeNum >> 5) & 0x3F;
    var bits_11to15 = (timeNum >> 11) & 0x1F;

    var hours:Int = bits_11to15 % 24;
    var minutes:Int = bits_5to10 % 60;
    var seconds:Int = bits_0to4 * 2;

    var dateNum:Int = lastModifiedDate.getUInt16(0);
    bits_0to4 = dateNum & 0x1F;
    var bits_5to8 = (dateNum >> 5) & 0xF;
    var bits_9to15 = (dateNum >> 9);

    var year = 1980 + bits_9to15;
    var month = (bits_5to8 - 1) % 12;
    var date = bits_0to4 % 31;

    return new Date(year, month, date, hours, minutes, seconds);
  }
}

/**
 * The local file header for a file in a ZIP file.
 */
@:nullSafety
class LocalFileHeader extends Header
{
  /**
   * Local file header signature = 0x04034b50 (PK♥♦ or "PK\3\4")
   */
  public static inline final HEADER_SIGNATURE:Int = 0x04034B50;

  /**
   * Version needed to extract (minimum)
   */
  public var minVersionForExtraction:Int = 0;

  /**
   * General purpose bit flag
   */
  public var generalPurposeBitFlag:EnumFlags<GeneralPurposeFlags> = new EnumFlags(0);

  /**
   * Compression method; e.g. none = 0, DEFLATE = 8 (or "\0x08\0x00")
   * Converted to a Haxe enum.
   */
  public var compressionMethod:CompressionMethod = NONE;

  /**
   * Date and time of last modification, parsed from MSDOS format.
   */
  public var lastModifiedDateTime:Date = Date.fromTime(0);

  /**
   * CRC-32 of uncompressed data
   */
  public var crc32code:Bytes = Bytes.alloc(0);

  /**
   * Compressed size (or 0xffffffff for ZIP64)
   */
  public var compressedSize:Int = 0;

  /**
   * Uncompressed size (or 0xffffffff for ZIP64)
   */
  public var uncompressedSize:Int = 0;

  /**
   * ZIP filename
   */
  public var fileName:String = '';

  /**
   * ZIP extra field
   */
  public var extraField:Bytes = Bytes.alloc(0);

  /**
   * Number of bytes consumed when reading the header.
   */
  public var bytesConsumed:Int = 0;

  /**
   * Byte offset in the file from where to read the data.
   * Populated by `getLocalFileHeaderOf` after the header is read.
   */
  public var dataOffset:Int = -1; // offset in the file from where to read the data

  public function new(fileInput:FileInput, startOffset:Int = 0)
  {
    this.fileInput = fileInput;
    this.fileInput.seek(startOffset, SeekCur);

    // These fields are being read in the order they are defined in the spec.

    signature = getBytesFromFile(4);

    minVersionForExtraction = getBytesFromFile(2).getUInt16(0);
    generalPurposeBitFlag = new EnumFlags(getBytesFromFile(2).getUInt16(0));
    compressionMethod = (getBytesFromFile(2).getUInt16(0) == 0) ? NONE : DEFLATE;

    var lastModifiedTime = getBytesFromFile(2);
    var lastModifiedDate = getBytesFromFile(2);
    lastModifiedDateTime = parseMSDOSDate(lastModifiedTime, lastModifiedDate);

    crc32code = getBytesFromFile(4);

    compressedSize = getBytesFromFile(4).getInt32(0);
    uncompressedSize = getBytesFromFile(4).getInt32(0);

    var fileNameLength = getBytesFromFile(2);
    var extraFieldLength = getBytesFromFile(2);

    fileName = getBytesFromFile(fileNameLength.getUInt16(0)).toString();

    extraField = getBytesFromFile(extraFieldLength.getUInt16(0));

    bytesConsumed = 30 + fileNameLength.getUInt16(0) + extraFieldLength.getUInt16(0) - 1;
  }

  /**
   * Reads the bytes of the local file from the input ZIP it is associated with,
   * decompressing them if necessary.
   *
   * @return The bytes of the local file.
   */
  public function readData():Bytes
  {
    if (fileInput == null) throw 'Tried to read file without a valid handle!';
    if (compressedSize == 0) throw 'Tried to read file "$fileName" with size 0.';

    fileInput.seek(dataOffset, SeekBegin);
    var bytesBuf = new haxe.io.BytesBuffer();

    var bytesToReturn = Bytes.alloc(compressedSize);
    var bytesRead = fileInput.readBytes(bytesToReturn, 0, compressedSize);

    if (bytesRead < compressedSize)
    {
      bytesBuf.addBytes(bytesToReturn, 0, bytesRead);
      while (bytesRead < compressedSize)
      {
        bytesRead += fileInput.readBytes(bytesToReturn, 0, compressedSize - bytesRead);
        bytesBuf.addBytes(bytesToReturn, 0, compressedSize - bytesRead);
      }
      bytesToReturn = bytesBuf.getBytes();
    }

    return (this.compressionMethod == DEFLATE) ? Util.unzipBytes(bytesToReturn) : bytesToReturn;
  }

  /**
   * Closes the file handle for this header, if it exists.
   * Note that this will render the header invalid for reading data,
   * so it should only be called when it is no longer needed.
   */
  public function cleanupFileHandle()
  {
    if (fileInput != null)
    {
      fileInput.close();
      fileInput = null;
    }
  }

  /**
   * Determine if the header is valid by checking the signature.
   */
  public function isValid()
  {
    if (fileInput == null) return false;
    if (compressedSize + uncompressedSize == 0 && !generalPurposeBitFlag.has(DATA_DESCRIPTOR)) return false;
    if (signature.getInt32(0) != HEADER_SIGNATURE) return false;

    return true;
  }

  public function toString()
  {
    return '
        signature: ${signature.toHex()}
        minimum version to extract: $minVersionForExtraction
        general purpose bit flags: $generalPurposeBitFlag
        compression method: $compressionMethod
        last modified date: $lastModifiedDateTime
        crc32: ${crc32code.toHex()}
        compressed size: $compressedSize
        uncompressed size: $uncompressedSize
        file name: $fileName
        extra field bits: ${extraField.toHex()}
        bytes consumed: $bytesConsumed
        ';
  }
}

/**
 * The central directory file header for a file in a ZIP file.
 */
@:nullSafety
class CentralDirectoryFileHeader extends Header
{
  /**
   * Central directory file header signature = 0x02014b50
   */
  public static inline final HEADER_SIGNATURE:Int = 0x02014B50;

  /**
   * Version made by
   */
  public var versionMadeBy:Int = 0;

  /**
   * Version needed to extract (minimum)
   */
  public var versionToExtract:Int = 0;

  /**
   * General purpose bit flag
   */
  public var generalPurposeBitFlag:EnumFlags<GeneralPurposeFlags> = new EnumFlags(0);

  /**
   * Compression method (none or deflate)
   */
  public var compressionMethod:CompressionMethod = NONE;

  /**
   * Last modified date and time, parsed from MSDOS format
   */
  public var lastModifiedDateTime:Date = Date.fromTime(0);

  /**
   * CRC-32 of uncompressed data
   */
  public var crc32code:Bytes = Bytes.alloc(0);

  /**
   * Compressed size (or 0xffffffff for ZIP64)
   */
  public var compressedSize:Int = 0;

  /**
   * Uncompressed size (or 0xffffffff for ZIP64)
   */
  public var uncompressedSize:Int = 0;

  /**
   * File name length
   */
  private var fileNameLength:Int = 0;

  /**
   * Extra field length
   */
  private var extraFieldLength:Int = 0;

  /**
   * File comment length
   */
  private var fileCommentLength:Int = 0;

  /**
   * Disk number where file starts (or 0xffff for ZIP64)
   */
  public var diskNumber:Int = 0;

  /**
   * Internal file attributes
   */
  private var internalFileAttrib:Bytes = Bytes.alloc(0);

  /**
   * External file attributes
   */
  private var externalFileAttrib:Bytes = Bytes.alloc(0);

  /**
   * Relative offset of local file header (or 0xffffffff for ZIP64).
   * This is the number of bytes between the start of the first disk on which the file occurs,
   * and the start of the local file header.
   * This allows software reading the central directory to locate the position of the file inside the ZIP file.
   */
  public var localFileHeaderOffset:Int = 0;

  /**
   * File name
   */
  public var fileName:String = '';

  /**
   * Extra field
   */
  public var extraField:Bytes = Bytes.alloc(0);

  /**
   * File comment
   */
  public var fileComment:String = '';

  /**
   * Number of bytes consumed by this header.
   */
  public var bytesConsumed:Int = 0;

  public function new(fileInput:FileInput, startOffset:Int = 0)
  {
    this.fileInput = fileInput;
    this.fileInput.seek(startOffset, SeekCur);

    // These fields are being read in the order they are defined in the spec.

    signature = getBytesFromFile(4);
    versionMadeBy = getBytesFromFile(2).getUInt16(0);
    versionToExtract = getBytesFromFile(2).getUInt16(0);
    generalPurposeBitFlag = new EnumFlags(getBytesFromFile(2).getUInt16(0));
    compressionMethod = (getBytesFromFile(2).getUInt16(0) == 0) ? NONE : DEFLATE;

    var lastModifiedTime = getBytesFromFile(2);
    var lastModifiedDate = getBytesFromFile(2);
    lastModifiedDateTime = parseMSDOSDate(lastModifiedTime, lastModifiedDate);

    crc32code = getBytesFromFile(4);
    compressedSize = getBytesFromFile(4).getInt32(0);
    uncompressedSize = getBytesFromFile(4).getInt32(0);

    fileNameLength = getBytesFromFile(2).getUInt16(0);
    extraFieldLength = getBytesFromFile(2).getUInt16(0);
    fileCommentLength = getBytesFromFile(2).getUInt16(0);

    diskNumber = getBytesFromFile(2).getUInt16(0);
    internalFileAttrib = getBytesFromFile(2);
    externalFileAttrib = getBytesFromFile(4);
    localFileHeaderOffset = getBytesFromFile(4).getInt32(0);

    fileName = getBytesFromFile(fileNameLength).toString();
    extraField = getBytesFromFile(extraFieldLength);
    fileComment = getBytesFromFile(fileCommentLength).toString();

    bytesConsumed = 46 + fileNameLength + extraFieldLength + fileCommentLength - 1;

    // We shouldn't need this anymore...
    this.fileInput = null;
  }

  /**
   * Validate the header signature matches the expected value.
   */
  public function isValid()
  {
    return signature.getInt32(0) == HEADER_SIGNATURE;
  }

  public function toString()
  {
    return '
        version made by: $versionMadeBy
        version to extract: $versionToExtract
        general purpose bit flags: $generalPurposeBitFlag
        compression method: $compressionMethod
        last modified date: $lastModifiedDateTime
        crc32: ${crc32code.toHex()}
        compressed size: $compressedSize
        uncompressed size: $uncompressedSize
        disk number: $diskNumber
        internal file attribute: ${internalFileAttrib.toHex()}
        external file attribute: ${externalFileAttrib.toHex()}
        local file header offset: $localFileHeaderOffset
        file name: $fileName
        extra field length (in hex): 0x${StringTools.hex(extraFieldLength)}
        extra field: 0x${extraField.toHex()}
        file comment: $fileComment
        bytes consumed: $bytesConsumed
        ';
  }
}

/**
 * The end of central directory record for a ZIP file.
 * Provides information like how many central directory records are present in the file,
 * and where the central directory is located.
 */
@:nullSafety
class EndOfCentralDirectoryRecord extends Header
{
  /**
   * Size in bytes of a record without a comment, the minimum.
   */
  public static inline final MIN_SIZE:Int = 22;

  /**
   * Size in bytes of a record with the longest possible comment, the maximum.
   */
  public static inline final MAX_SIZE:Int = MIN_SIZE + 0xFFFF;

  /**
   * End of central directory signature = 0x06054b50
   */
  public static inline final SIGNATURE:Int = 0x06054B50;

  /**
   * Number of this disk (or 0xffff for ZIP64)
   */
  public var diskNumber:Int = 0;

  /**
   * Disk where central directory starts (or 0xffff for ZIP64)
   */
  public var startDisk:Int = 0;

  /**
   * Number of central directory records on this disk (or 0xffff for ZIP64)
   */
  public var cdrsOnDisk:Int = 0;

  /**
   * Total number of central directory records (i.e. the number of files) (or 0xffff for ZIP64)
   */
  public var cdrsTotal:Int = 0;

  /**
   * Size of central directory (bytes) (or 0xffffffff for ZIP64)
   */
  public var cdrSize:Int = 0;

  /**
   * Offset of start of central directory, relative to start of archive (or 0xffffffff for ZIP64)
   */
  public var cdrOffset:Int = 0;

  /**
   * Length of the comment string, in bytes.
   */
  private var commentLength:Int = 0;

  /**
   * Comment string.
   */
  public var comment:String = '';

  public function new(fileInput:FileInput, startOffset:Int = 0)
  {
    this.fileInput = fileInput;
    this.fileInput.seek(startOffset, SeekCur);

    // These fields are being read in the order they are defined in the spec.

    signature = getBytesFromFile(4);

    diskNumber = getBytesFromFile(2).getUInt16(0); // 0xffff = 65535
    startDisk = getBytesFromFile(2).getUInt16(0);
    cdrsOnDisk = getBytesFromFile(2).getUInt16(0);
    cdrsTotal = getBytesFromFile(2).getUInt16(0);

    cdrSize = getBytesFromFile(4).getInt32(0);
    cdrOffset = getBytesFromFile(4).getInt32(0);

    commentLength = getBytesFromFile(2).getUInt16(0);

    comment = getBytesFromFile(commentLength).toString();

    // We shouldn't need this anymore...
    this.fileInput = null;
  }

  public function toString()
  {
    return '
          signature: ${signature.toHex()} | ${signature.getInt32(0)}
          disk #: $diskNumber
          CDR start disk #: $startDisk
          # of CDRs on disk: $cdrsOnDisk
          # of CDRs total: $cdrSize
          CDR offset: $cdrOffset
          comment: $comment';
  }
}
#end
