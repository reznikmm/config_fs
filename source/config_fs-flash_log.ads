--  SPDX-FileCopyrightText: 2026 Max Reznik <reznikmm@gmail.com>
--
--  SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
------------------------------------------------------------------

with Interfaces;

generic
   type CRC_Context is private
     with Preelaborable_Initialization;

   with procedure Reset (Ctx : out CRC_Context) is <>;
   with procedure Update
     (Ctx : in out CRC_Context; Item : Interfaces.Unsigned_8) is <>;
   with function Value
     (Ctx : CRC_Context) return Interfaces.Unsigned_16 is <>;
   --  CRC8 uses the low eight bits of Value.

   type Parameter_Value is private;

   with function "+"
     (Left, Right : Parameter_Value) return Parameter_Value is <>;

   with function To_Parameter_Value
     (Value : Natural) return Parameter_Value;

   type Parameter_Kind is (<>);

   with procedure To_Parameter_Kind
     (Value   : String;
      Kind    : out Parameter_Kind;
      Success : out Boolean) is <>;
   --  Convert parameter name to kind

   with procedure To_Parameter_Name
     (Value : out String;
      Kind  : Parameter_Kind) is <>;
   --  Convert parameter kind to name

   type Database is limited private;

   with function Get_Parameter_Value
     (DB : Database; Kind : Parameter_Kind) return Parameter_Value is <>;

   with procedure Set_Parameter_Value
     (DB    : in out Database;
      Kind  : Parameter_Kind;
      Value : Parameter_Value) is <>;

   with procedure Set_File_Metadata
     (DB     : in out Database;
      Kind   : Parameter_Kind;
      Offset : Interfaces.Unsigned_32;
      Length : Interfaces.Unsigned_16) is <>;
   --  The database owns committed metadata.
   --  Close publishes its replacement after the final write is acknowledged
   --  by the next Process_IO call. Do not change metadata during an operation.

   with function File_Exists
     (DB   : Database;
      Kind : Parameter_Kind) return Boolean is <>;
   --  Check if the file has been created already.

   First_Bitmask : Parameter_Kind := Parameter_Kind'Last;
   Last_Bitmask  : Parameter_Kind := Parameter_Kind'Pred (First_Bitmask);
   --  Bitmask fields must be in First_Bitmask .. Last_Bitmask. The first
   --  Parameter_Kind must not be a bitmask (see the private part).

   First_File : Parameter_Kind := Parameter_Kind'Last;
   Last_File  : Parameter_Kind := Parameter_Kind'Pred (First_File);
   --  File names use a disjoint range from bitmask parameters.

package Config_FS.Flash_Log
  with SPARK_Mode => On
is
   pragma Pure;

   type Flash_Log_State is limited private;
   --  This type represents the flash log that keeps records of parameter
   --  values. In the default state the log is ready to read data from a flash.
   --  To recover written values and to make the state ready fo parameter
   --  update IO actions should be performed. Call Process_IO to do this.

   function Is_Ready (Self : Flash_Log_State) return Boolean;
   --  Check that all maintenance work has been completed and the journal is
   --  ready to record changes.

   type Operation_Result is (Success, No_Space);

   function Last_Result (Self : Flash_Log_State) return Operation_Result;
   --  Result of the latest requested operation. Rejected operations emit no
   --  writes and preserve previously accepted data.

   type IO_Action_Kind is (Read, Write);

   subtype Chunk_Offset is Natural range 0 .. 16;

   subtype Byte is Interfaces.Unsigned_8;

   type Byte_Array is array (Positive range <>) of Byte;

   use type Interfaces.Unsigned_32;

   type IO_Action
     (Kind : IO_Action_Kind := Read;
      Size : Chunk_Offset := 0) is
   record
      Offset : Interfaces.Unsigned_32 := 0;
      Data   : Byte_Array (1 .. Size) := [others => 0];
   end record
     with Dynamic_Predicate =>
       IO_Action.Size mod 4 = 0 and then IO_Action.Offset mod 4 = 0;
   --
   --  Input/Output action to implement the parameter log.
   --  We want Offset, Data'Length and Data'Position to be word aligned to
   --  allow mapping to 32-bit words in an implementation.

   No_Action : constant IO_Action := (Read, 0, 0, others => <>);

   function Expected_Data_Size (Self : Flash_Log_State) return Chunk_Offset;
   --  Size of the action data that the next Process_IO call inspects, zero if
   --  it ignores the action. It is the size of the action returned by the
   --  previous Process_IO call.

   procedure Process_IO
     (Self   : in out Flash_Log_State;
      Action : in out IO_Action;
      DB     : in out Database)
     with Pre =>
       not Action'Constrained
       and then Expected_Data_Size (Self) in 0 | Action.Size,
     Post => Expected_Data_Size (Self) in 0 | Action.Size;
   --  Call this to get I/O actions to be executed until Is_Ready returns True.
   --  Pass the action returned by the previous call back, with Data filled
   --  for a Read action. Process_IO relies on Data only, not on Offset.

   subtype File_Name_Index is Parameter_Kind range First_File .. Last_File;

   function File_Is_Open (Self : Flash_Log_State) return Boolean;

   pragma Warnings
     (GNATprove, Off, "unused variable ""Kind""",
      Reason => "In an instance without files Open_File is never called");

   procedure Open_File
     (Self : in out Flash_Log_State; Kind : File_Name_Index)
     with Pre  => Is_Ready (Self) and not File_Is_Open (Self),
          Post => Expected_Data_Size (Self) = 0;

   pragma Warnings (GNATprove, On, "unused variable ""Kind""");

   function File_Space_Left (Self : Flash_Log_State) return Natural
     with Pre => File_Is_Open (Self);
   --  Number of payload bytes that still fit into the open file: limited by
   --  the maximum file length (65,534 bytes) and by the free space in flash.

   procedure Write_File
     (Self : in out Flash_Log_State; Data : Byte_Array)
     with Pre =>
       Is_Ready (Self)
       and then File_Is_Open (Self)
       and then Data'Length <= 16
       and then Data'Length <= File_Space_Left (Self),
     Post => Expected_Data_Size (Self) = 0;
   --
   --  Append up to 16 bytes; split larger input in the caller. The input is
   --  copied and can be released immediately. Drain Process_IO to No_Action
   --  after each operation.

   procedure Close_File (Self : in out Flash_Log_State)
     with Pre  => Is_Ready (Self) and then File_Is_Open (Self),
          Post => Expected_Data_Size (Self) = 0;
   --
   --  Flush padding, length and CRC before publishing the closed marker.

   procedure Change_Parameter_Value
     (Self   : in out Flash_Log_State;
      Kind   : Parameter_Kind;
      Value  : Parameter_Value)
        with Pre  => Is_Ready (Self)
          and then Kind not in First_File .. Last_File,
             Post => Expected_Data_Size (Self) = 0;
   --  Notify about a change in the value of a parameter. This call prepares
   --  the data to be written to the log, and the real work is done when
   --  Process_IO is called.

   procedure Increment_Parameter_Value
     (Self    : in out Flash_Log_State;
      Kind    : Parameter_Kind;
      Is_Full : out Boolean)
        with Pre  => Is_Ready (Self)
          and then Kind in First_Bitmask .. Last_Bitmask,
             Post => Expected_Data_Size (Self) = 0;
   --  Notify about a change in the value of a parameter by incrementing it.
   --  This is an optimized version of Change_Parameter_Value operation that
   --  takes 8 bytes per 56 (7x8=56) updates in opposed to 8 bytes per update.
   --  Return True if all bits are used and the next update will allocate next
   --  8 bytes of the log. This call prepares the data to be written to the
   --  log, and the real work is done when Process_IO is called.
   --
   --  TODO:  If we have no Change_Parameter_Value for bitmask then
   --  Increment_Parameter_Value could be lost as another parameter changed.
   --
   --  TODO:  It fails if default value for bitmap parameter is not zero.

   Increment_Batch_Size : constant Positive;
   --  Number of Increment_Parameter_Value calls before all bits are used and
   --  next record is allocated (when Is_Full = True is returned).

private

   pragma Compile_Time_Error
     (Parameter_Value'Size /= 32, "Parameter_Value should be 32-bit type");

   pragma Compile_Time_Error
     (First_Bitmask = Parameter_Kind'First,
      "First parameter can't be the first kind");
   --  To prevent misinterpretation tombstone (others => 0) and bitmap record

   type Internal_State_Kind is
     (Reset, Mounting, Read_Name, Check_Blob, Find_End_Of_Log,
      Read_Log, Read_File_Blob, Write_Name,
      Write_Value, Increment_Value, File_Record, File_Header, File_Data,
      File_Padding, File_Length_CRC, File_Marker, File_Complete,
      Ready, Error);

   Flash_Size   : constant := 128 * 1024;
   Head_Size    : constant := 16;
   Name_Size    : constant := 16;
   Header_Size  : constant := Head_Size + 255 * Name_Size;
   Record_Size  : constant := 8;
   Max_Zeros    : constant := (Record_Size - 1) * 8;
   Record_Count : constant :=
     (Flash_Size - Head_Size - 255 * Name_Size) / Record_Size;

   type Record_Index is range 0 .. Record_Count;

   type Internal_State (Kind : Internal_State_Kind := Reset) is record
      case Kind is
         when Find_End_Of_Log =>
            From : Record_Index;
            To   : Record_Index;

         when Read_Log | Read_File_Blob =>
            Offset : Interfaces.Unsigned_32;
            Left   : Interfaces.Unsigned_8;
            --  Changes to read, 255 mean "unknown yet"

            case Kind is
               when Read_File_Blob =>
                  File_Name : Parameter_Kind;
                  --  File whose blob header is being read
               when others =>
                  null;
            end case;

         when Write_Name | Write_Value | Increment_Value =>
            Name : Parameter_Kind;

            case  Kind is
               when Write_Value =>
                  Value : Parameter_Value;
               when others =>
                  null;
            end case;

         when others =>
            null;
      end case;
   end record;

   use type Byte;
   use type Interfaces.Unsigned_16;

   type Bitmask_State is record
      Offset : Interfaces.Unsigned_32 := 0;
      --  0 if not active bitmask record
      Zeros  : Byte range 0 .. Max_Zeros := 0;  --  Number of used bits
   end record;

   type Bitmask_State_Array is array
     (First_Bitmask .. Last_Bitmask) of Bitmask_State;

   type Boolean_Array is array (Parameter_Kind) of Boolean;
   pragma Pack (Boolean_Array);

   type Index_Array is array (Parameter_Kind) of Byte;
   pragma Pack (Index_Array);

   subtype File_Buffer is Byte_Array (1 .. 24);

   type Open_File_State (Opened : Boolean := False) is record
      case Opened is
         when False =>
            null;
         when True =>
            Name       : File_Name_Index;
            Blob_Start : Interfaces.Unsigned_32;
            File_Size  : Interfaces.Unsigned_16 range 0 .. 65_534;
            Buffered   : Natural range 0 .. 24;
            Buffer     : File_Buffer;
            File_CRC   : CRC_Context;
      end case;
   end record;
   --  State of the file being written. Only exists after Open_File.

   type Flash_Log_State is limited record
      State      : Internal_State := (Kind => Reset);
      Result     : Operation_Result := Success;
      Next_Blob  : Interfaces.Unsigned_32 := Header_Size;
      File       : Open_File_State;
      Next_Log   : Interfaces.Unsigned_32 := Flash_Size - Record_Size;
      --  Set by Find_End_Of_Log
      Bitmask    : Bitmask_State_Array;  --  Set by Read_Log,
      Next_Name  : Interfaces.Unsigned_8 := 0;  --  Set by Write_Name, Read_Name
      Changed    : Interfaces.Unsigned_8 := 0;  --  Set by Read_Log,
      --  How much unique parameter we have changed already
      Change_Set : Boolean_Array := [others => False];
      --  If parameter or file X is ever changed
      Index      : Index_Array := [others => 16#FF#];
      --  Internal index for each parameter
   end record
     with Type_Invariant => Is_Consistent (Flash_Log_State);

   function Align_8
     (Length : Interfaces.Unsigned_16) return Interfaces.Unsigned_32 is
       ((Interfaces.Unsigned_32 (Length) + 7) / 8 * 8)
     with Post =>
       Align_8'Result mod 8 = 0
       and then Align_8'Result >= Interfaces.Unsigned_32 (Length)
       and then Align_8'Result <= Interfaces.Unsigned_32 (Length) + 7;
   --  Length rounded up to a multiple of eight

   function Is_Consistent (Self : Flash_Log_State) return Boolean is
     (Self.Next_Blob mod Record_Size = 0
      and then Self.Next_Blob <= Flash_Size - Record_Size
      and then Self.Next_Log mod Record_Size = 0
      and then Self.Next_Log <= Flash_Size - Record_Size
      and then
        (for all Item of Self.Bitmask => Item.Offset mod Record_Size = 0)
      and then
        (case Self.State.Kind is
            when Reset | Mounting =>
              Self.Next_Name = 0 and then not Self.File.Opened,
            when Read_Name =>
              Self.Next_Name < 255 and then not Self.File.Opened,
            when Check_Blob | Write_Name | Error =>
              not Self.File.Opened,
            when Find_End_Of_Log =>
              Self.State.From <= Self.State.To
                and then Self.State.To < Record_Count
                and then not Self.File.Opened,
            when Read_Log | Read_File_Blob =>
              Self.State.Offset mod Record_Size = 0
                and then Self.State.Offset <= Flash_Size - Record_Size
                and then not Self.File.Opened,
            when Increment_Value =>
              Self.State.Name in First_Bitmask .. Last_Bitmask,
            when File_Record =>
              Self.File.Opened
                and then Self.File.File_Size = 0
                and then Self.File.Blob_Start = Self.Next_Blob
                and then Self.Next_Blob + 16 <= Self.Next_Log,
            when File_Header .. File_Complete =>
              Self.File.Opened,
            when Write_Value | Ready => True)
      and then
        (if Self.File.Opened then
           Self.File.Blob_Start mod Record_Size = 0
             and then Self.File.Blob_Start <= Flash_Size - 2 * Record_Size
             and then (if Self.State.Kind /= File_Record
                       then Self.Next_Blob = Self.File.Blob_Start + 8
                         + Align_8 (Self.File.File_Size))
             and then (if Self.State.Kind /= File_Data
                       then Self.File.Buffered < Record_Size)
             and then
               (if Self.State.Kind not in File_Length_CRC .. File_Complete
                then Self.File.Buffered <= Natural (Self.File.File_Size)
                  and then (Natural (Self.File.File_Size)
                              - Self.File.Buffered) mod Record_Size = 0)));
   --  Alignment and bounds kept between calls; they make every IO_Action
   --  well-formed and every array access valid.

   function Is_Ready (Self : Flash_Log_State) return Boolean is
     (Self.State.Kind = Ready);

   function Last_Result (Self : Flash_Log_State) return Operation_Result is
     (Self.Result);

   function File_Is_Open (Self : Flash_Log_State) return Boolean is
     (Self.File.Opened);

   Max_File_Size : constant := 65_534;

   function File_Space_Left (Self : Flash_Log_State) return Natural is
     (if Self.Next_Log > Self.File.Blob_Start + 8
        and then Interfaces.Unsigned_32'Min
          ((Self.Next_Log - Self.File.Blob_Start - 8) / 8 * 8, Max_File_Size)
          > Interfaces.Unsigned_32 (Self.File.File_Size)
      then Natural
        (Interfaces.Unsigned_32'Min
           ((Self.Next_Log - Self.File.Blob_Start - 8) / 8 * 8, Max_File_Size)
         - Interfaces.Unsigned_32 (Self.File.File_Size))
      else 0);
   --  Largest payload length whose 8-byte aligned blob fits in flash minus
   --  the current file size.

   function Expected_Data_Size (Self : Flash_Log_State) return Chunk_Offset is
     (case Self.State.Kind is
         when Mounting | Read_Name => Name_Size,
         when Check_Blob | Find_End_Of_Log | Read_Log | Read_File_Blob =>
           Record_Size,
         when others => 0);

   Increment_Batch_Size : constant Positive := (Record_Size - 1) * Byte'Size;

end Config_FS.Flash_Log;
