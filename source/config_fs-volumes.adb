--  SPDX-FileCopyrightText: 2026 Max Reznik <reznikmm@gmail.com>
--
--  SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
------------------------------------------------------------------

with Ada.Unchecked_Conversion;

package body Config_FS.Volumes
  with SPARK_Mode => On
is

   pragma Warnings
     (GNATprove, Off, "statement has no effect",
      Reason => "First_File <= Last_File is static in an instance");

   Magic : constant Byte_Array := [16#50#, 16#4C#, 16#4F#, 16#47#, 16#02#];

   subtype Word is Byte_Array (1 .. 4);
   subtype Record_Data is Byte_Array (1 .. Record_Size);
   subtype Name_Data is Byte_Array (1 .. Name_Size);

   function Is_Empty_Record (Data : Byte_Array) return Boolean
     is (Data = [1 .. Record_Size => 16#FF#]);

   function Middle_Index
     (From : Record_Index;
      To   : Record_Index) return Record_Index is
       ((From + To) / 2)
     with Pre => From <= To,
       Post => Middle_Index'Result in From .. To;

   function Record_Offset
     (Index : Record_Index) return Interfaces.Unsigned_32 is
       (Flash_Size - Record_Size * (Interfaces.Unsigned_32 (Index) + 1))
     with Post =>
       Record_Offset'Result mod Record_Size = 0
       and then Record_Offset'Result <= Flash_Size - Record_Size;
   --  Offset of the record slot with given index, counting from the end

   function CRC (Data : Byte_Array) return Byte;

   procedure Find_Parameter
     (Self   : Volume;
      Index  : Byte;
      Result : out Parameter_Kind;
      Found  : out Boolean);

   function To_Value (Data : Byte_Array) return Parameter_Value
     with Pre => Data'Length >= Word'Length;

   function Ordinary_Record
     (Kind    : Byte;
      Value   : Parameter_Value;
      Changed : Byte) return Record_Data;

   subtype Positive_Zero_Count is Positive range 1 .. Max_Zeros;
   subtype Partial_Zero_Count is Positive range 1 .. 7;

   function Mask (Count : Partial_Zero_Count) return Byte is
     (Interfaces.Shift_Left (1, 8 - Count) - 1);
   --  Return a byte value with given zero bits. Mask(1) = 0x7F, Mask(7) = 1

   function Bitmask_Record
     (Kind  : Byte;
      Zeros : Positive_Zero_Count) return Record_Data;

   function Count_Zeros (Data : Byte_Array) return Natural
     with Pre  => Data'Length <= Record_Size,
          Post => Count_Zeros'Result <= 8 * Data'Length;

   procedure Lemma_Align_8_Below
     (Length : Interfaces.Unsigned_16;
      Limit  : Interfaces.Unsigned_32)
     with Ghost,
       Global => null,
       Pre  => Interfaces.Unsigned_32 (Length) <= Limit
         and then Limit mod 8 = 0
         and then Limit <= Flash_Size,
       Post => Align_8 (Length) <= Limit;
   --  Rounding up to eight bytes does not cross an aligned limit

   procedure Lemma_Align_8_Below
     (Length : Interfaces.Unsigned_16;
      Limit  : Interfaces.Unsigned_32) is null;

   procedure Lemma_File_Space_Left (Self : Volume)
     with Ghost,
       Global => null,
       Pre  => Is_Consistent (Self) and then Self.File.Opened,
       Post =>
         (if File_Space_Left (Self) > 0 then
            Natural (Self.File.File_Size) + File_Space_Left (Self)
              <= Max_File_Size
            and then Self.Next_Log > Self.File.Blob_Start + 8
            and then Interfaces.Unsigned_32 (Self.File.File_Size)
              + Interfaces.Unsigned_32 (File_Space_Left (Self))
              <= (Self.Next_Log - Self.File.Blob_Start - 8) / 8 * 8);
   --  Bounds that follow from a positive File_Space_Left

   procedure Lemma_File_Space_Left (Self : Volume) is null;

   function Low (Value : Interfaces.Unsigned_16) return Byte is
     (Byte (Value mod 256));

   function High (Value : Interfaces.Unsigned_16) return Byte is
     (Byte (Value / 256));

   function To_Unsigned_16 (Low, High : Byte) return Interfaces.Unsigned_16 is
     (Interfaces.Unsigned_16 (Low) + Interfaces.Unsigned_16 (High) * 256);

   function To_String (Data : Name_Data) return String
     with Post => To_String'Result'First = 1
       and then To_String'Result'Length = Name_Size;

   function To_Bytes (Text : String) return Name_Data
     with Pre => Text'Length = Name_Size;

   --------------------
   -- Bitmask_Record --
   --------------------

   function Bitmask_Record
     (Kind  : Byte;
      Zeros : Positive_Zero_Count) return Record_Data
   is
      Result : Record_Data := [others => Byte'Last];
   begin
      for J in 1 .. Zeros / 8 loop
         Result (J) := 0;
      end loop;

      if Zeros mod 8 /= 0 then
         Result (Zeros / 8 + 1) := Mask (Zeros mod 8);
      end if;

      Result (8) := Kind;

      return Result;
   end Bitmask_Record;

   ----------------------------
   -- Change_Parameter_Value --
   ----------------------------

   procedure Change_Parameter_Value
     (Self   : in out Volume;
      Kind   : Parameter_Kind;
      Value  : Parameter_Value) is
   begin
      Self.State := (Write_Value, Kind, Value);
   end Change_Parameter_Value;

   ----------------
   -- Close_File --
   ----------------

   procedure Close_File (Self : in out Volume) is
   begin
      if Self.File.Buffered = 0 then
         Self.State := (Kind => File_Length_CRC);
      else
         Self.State := (Kind => File_Padding);
      end if;
   end Close_File;

   -----------------
   -- Count_Zeros --
   -----------------

   function Count_Zeros (Data : Byte_Array) return Natural is
      Result : Natural := 0;
   begin
      for J in Data'Range loop
         for Bit in 0 .. 7 loop
            if (Interfaces.Shift_Right (Data (J), Bit) and 1) = 0 then
               Result := Result + 1;
            end if;

            pragma Loop_Invariant
              (Result <= 8 * (J - Data'First) + Bit + 1);
         end loop;

         pragma Loop_Invariant (Result <= 8 * (J - Data'First + 1));
      end loop;

      return Result;
   end Count_Zeros;

   ---------
   -- CRC --
   ---------

   function CRC (Data : Byte_Array) return Byte is
      Ctx : CRC_Context;
   begin
      Reset (Ctx);
      for Item of Data loop
         Update (Ctx, Item);
      end loop;

      return Low (Value (Ctx));
   end CRC;

   --------------------
   -- Find_Parameter --
   --------------------

   procedure Find_Parameter
     (Self   : Volume;
      Index  : Byte;
      Result : out Parameter_Kind;
      Found  : out Boolean) is
   begin
      Result := Parameter_Kind'First;

      if Index = 16#FF# then
         --  Erased index: no name was assigned
         Found := False;
         return;
      end if;

      for J in Parameter_Kind loop
         if Self.Index (J) = Index then
            Result := J;
            Found := True;
            return;
         end if;
      end loop;

      Found := False;
   end Find_Parameter;

   -------------------------------
   -- Increment_Parameter_Value --
   -------------------------------

   procedure Increment_Parameter_Value
     (Self    : in out Volume;
      Kind    : Parameter_Kind;
      Is_Full : out Boolean) is
   begin
      Self.State := (Kind => Increment_Value, Name => Kind);
      Is_Full := Self.Bitmask (Kind).Zeros + 1 = Max_Zeros;
   end Increment_Parameter_Value;

   ---------------
   -- Open_File --
   ---------------

   procedure Open_File
     (Self : in out Volume; Kind : File_Name_Index) is
   begin
      if First_File <= Last_File then
         Self.File :=
           (Opened     => True,
            Name       => Kind,
            Blob_Start => Self.Next_Blob,
            File_Size  => 0,
            Buffered   => 0,
            Buffer     => [others => 0],
            File_CRC   => <>);

         Reset (Self.File.File_CRC);
         Self.State := (Kind => File_Record);
      end if;
   end Open_File;

   ---------------------
   -- Ordinary_Record --
   ---------------------

   function Ordinary_Record
     (Kind    : Byte;
      Value   : Parameter_Value;
      Changed : Byte) return Record_Data
   is
      function To_Unsigned_32 is
        new Ada.Unchecked_Conversion (Parameter_Value, Interfaces.Unsigned_32);

      Item   : constant Interfaces.Unsigned_32 := To_Unsigned_32 (Value);
      Result : Record_Data := [others => 0];
   begin
      Result (Word'Range) :=
        [Byte (Item mod 2 ** 8),
         Byte (Item / 2 ** 8 mod 2 ** 8),
         Byte (Item / 2 ** 16 mod 2 ** 8),
         Byte (Item / 2 ** 24)];
      Result (5) := Changed;
      Result (6) := 0;
      Result (7) := Kind;
      Result (8) := 16#FF#;

      Result (6) := CRC (Result);

      return Result;
   end Ordinary_Record;

   ----------------
   -- Process_IO --
   ----------------

   procedure Process_IO
     (Self   : in out Volume;
      Action : in out IO_Action;
      DB     : in out Database)
   is
      procedure Continue_Log_Read;
      --  Continue reading the log backward

      procedure Continue_Or_Finish;
      --  Continue reading the log backward unless all changed parameters
      --  and files have been found already.

      procedure Write_Missing_Name;
      --  Write missing name starting from given parameter.

      -----------------------
      -- Continue_Log_Read --
      -----------------------

      procedure Continue_Log_Read is
      begin
         if Self.State.Offset = Flash_Size - Record_Size then
            --  The oldest end of the log, we are done
            Action := No_Action;
            Self.State := (Kind => Ready);

         else
            Action :=
              (Read,
               Size   => Record_Size,
               Offset => Self.State.Offset + Record_Size,
               Data   => <>);

            Self.State :=
              (Kind   => Read_Log,
               Offset => Action.Offset,
               Left   => Self.State.Left);
         end if;
      end Continue_Log_Read;

      ------------------------
      -- Continue_Or_Finish --
      ------------------------

      procedure Continue_Or_Finish is
      begin
         if Self.Changed = Self.State.Left then
            Action := No_Action;
            Self.State := (Kind => Ready);
         else
            Continue_Log_Read;
         end if;
      end Continue_Or_Finish;

      ------------------------
      -- Write_Missing_Name --
      ------------------------

      procedure Write_Missing_Name is
         Candidate : Parameter_Kind := Parameter_Kind'First;
         Found     : Boolean := False;
      begin
         for J in Parameter_Kind loop
            if Self.Index (J) = 255 then
               Candidate := J;
               Found := True;
               exit;
            end if;
         end loop;

         if Found then
            if Self.Next_Name = 255 then
               Action := No_Action;
               Self.State := (Kind => Error);
               return;
            end if;

            declare
               Name : String (1 .. Name_Size);
            begin
               To_Parameter_Name (Name, Candidate);

               Action :=
                 (Write,
                  Size   => Name_Size,
                  Offset => Head_Size + Interfaces.Unsigned_32
                    (Self.Next_Name) * Name_Size,
                  Data   => To_Bytes (Name));
            end;

            Self.State := (Write_Name, Candidate);
            Self.Index (Candidate) := Self.Next_Name;
            Self.Next_Name := Self.Next_Name + 1;
         end if;
      end Write_Missing_Name;

   begin
      case Self.State.Kind is
         when Reset =>
            Self.Index := [others => 16#FF#];
            Self.Change_Set := [others => False];

            Self.Next_Name := 0;
            Self.Next_Log := Flash_Size - Record_Size;
            Self.Changed := 0;
            Self.Bitmask := [others => (Offset => 0, Zeros  => 0)];
            Self.Next_Blob := Header_Size;
            Self.File := (Opened => False);
            Action := (Read, Size => Head_Size, Offset => 0, Data => <>);
            Self.State := (Kind => Mounting);

            pragma Assert (Is_Consistent (Self));  --  Proof hint

         when Mounting =>
            if Action.Data (1 .. 5) = Magic then
               --  Magic found, read parameter names

               Action :=
                 (Read,
                  Size   => Name_Size,
                  Offset => Head_Size +
                    Interfaces.Unsigned_32 (Self.Next_Name) * Name_Size,
                  Data   => <>);

               Self.State := (Kind => Read_Name);

            elsif Action.Data = [1 .. Head_Size => 255] then
               --  Write header
               Action :=
                 (Write,
                  Size   => Name_Size,
                  Offset => 0,
                  Data   => Magic & 0 & [7 .. Name_Size => 255]);

               Self.State := (Kind => Mounting);

            else
               Action := No_Action;
               Self.State := (Kind => Error);
            end if;

            pragma Assert (Is_Consistent (Self));  --  Proof hint

         when Read_Name =>
            if Action.Data = [1 .. Name_Size => 16#FF#] then
               --  No more names, check blobs now
               Action := (Read, 8, Self.Next_Blob, others => <>);
               Self.State := (Kind => Check_Blob);
            else
               --  Found a name, look for corresponding parameter kind
               declare
                  Ok   : Boolean;
                  Kind : Parameter_Kind;
               begin
                  To_Parameter_Kind
                    (Value   => To_String (Action.Data),
                     Kind    => Kind,
                     Success => Ok);

                  if Ok then
                     Self.Index (Kind) := Self.Next_Name;
                  end if;
               end;

               Self.Next_Name := Self.Next_Name + 1;

               if Self.Next_Name = 255 then
                  --  All name slots are used, check blobs now
                  Action := (Read, 8, Self.Next_Blob, others => <>);
                  Self.State := (Kind => Check_Blob);
               else
                  Action :=
                    (Read,
                     Size   => Name_Size,
                     Offset => Head_Size +
                       Interfaces.Unsigned_32 (Self.Next_Name) * Name_Size,
                     Data   => <>);

                  Self.State := (Kind => Read_Name);
               end if;
            end if;

            pragma Assert (Is_Consistent (Self));  --  Proof hint

         when Check_Blob =>
            if Is_Empty_Record (Action.Data) then
               --  No name found, look for end of log now
               declare
                  From : constant Record_Index := 0;
                  To   : constant Record_Index := Record_Count - 1;
               begin
                  Action :=
                    (Read,
                     Size   => Record_Size,
                     Offset => Record_Offset (Middle_Index (From, To)),
                     Data   => <>);

                  Self.State :=
                    (Kind => Find_End_Of_Log,
                     From => From,
                     To   => To);
               end;
            elsif Action.Data (8) = 16#3F# then
               --  Closed blob: skip its header and payload
               declare
                  Next : constant Interfaces.Unsigned_32 :=
                    Self.Next_Blob + 8 +
                      Align_8
                        (To_Unsigned_16 (Action.Data (1), Action.Data (2)));
               begin
                  if Next <= Flash_Size - Record_Size then
                     Self.Next_Blob := Next;
                     Action := (Read, 8, Self.Next_Blob, others => <>);
                     Self.State := (Kind => Check_Blob);
                  else
                     --  Corrupted length: the blob crosses the chunk end
                     Action := No_Action;
                     Self.State := (Kind => Error);
                  end if;
               end;
            else
               --  Open or recovered blob: recovery is not implemented yet.
               --  Do not expose a writable state with an unknown blob end.
               Action := No_Action;
               Self.State := (Kind => Error);
            end if;

            pragma Assert (Is_Consistent (Self));  --  Proof hint

         when Find_End_Of_Log =>
            if Self.State.From = Self.State.To then
               declare
                  From : constant Record_Index := Self.State.From;
                  Next : constant Record_Index := From +
                    (if Is_Empty_Record (Action.Data) then 0 else 1);
                  --  Set Next to an empty record index
               begin
                  Self.Next_Log := Record_Offset (Next);
                  --  Set Self.Next_Log to an empty record offset
                  --  The slot at Header_Size remains reserved as a separator.

                  --  Start reading the log backward
                  Self.State :=
                    (Kind   => Read_Log,
                     Offset => Self.Next_Log,
                     Left   => 255);

                  Continue_Log_Read;

                  --  Write missing parameter names (may change state/action!)
                  Write_Missing_Name;
               end;
            else
               declare
                  Middle : constant Record_Index :=
                    Middle_Index (Self.State.From, Self.State.To);
                  --  Index of the record in Action.Data
                  From   : constant Record_Index :=
                    (if Is_Empty_Record (Action.Data) then Self.State.From
                     else Middle + 1);
                  To     : constant Record_Index :=
                    (if Is_Empty_Record (Action.Data)
                     then Record_Index'Max (From, Middle - 1)
                     else Self.State.To);
               begin
                  Action :=
                    (Read,
                     Size   => Record_Size,
                     Offset => Record_Offset (Middle_Index (From, To)),
                     Data   => <>);

                  Self.State :=
                    (Kind => Find_End_Of_Log,
                     From => From,
                     To   => To);
               end;
            end if;

            pragma Assert (Is_Consistent (Self));  --  Proof hint

         when Read_Log =>
            if Action.Data = [1 .. Record_Size => 0] then
               --  A tombstone occupies space but has no value.
               Continue_Log_Read;
            elsif Action.Data (7 .. 8) = [255, 255] then
               --  File record: [CRC8][Flags][Offset/8:u16][Changed][Name]
               --  The abandonment bit is normalized to one for the CRC.
               if CRC ((Action.Data with delta
                          1 => 0, 2 => Action.Data (2) or 1))
                 = Action.Data (1)
               then
                  declare
                     Kind  : Parameter_Kind;
                     Found : Boolean;
                  begin
                     Find_Parameter (Self, Action.Data (6), Kind, Found);

                     if Found
                       and then Kind in File_Name_Index
                       and then not Self.Change_Set (Kind)
                       and then (Action.Data (2) and 1) = 1
                     then
                        --  Not abandoned: bit 0 of Flags is active-low
                        if Self.State.Left = 255 then
                           Self.State.Left := Action.Data (5);
                        end if;

                        --  Read the blob header to check the file
                        Self.State :=
                          (Kind      => Read_File_Blob,
                           Offset    => Self.State.Offset,
                           Left      => Self.State.Left,
                           File_Name => Kind,
                           Blob      => Interfaces.Unsigned_32
                             (To_Unsigned_16
                                (Action.Data (3), Action.Data (4))) * 8);

                        Action :=
                          (Read,
                           Size   => 8,
                           Offset => Self.State.Blob,
                           Data   => <>);
                     else
                        Continue_Or_Finish;
                     end if;
                  end;
               else
                  Continue_Log_Read;
               end if;

            elsif Action.Data (Action.Data'Last) = 16#FF# then
               --  Ordinary record
               if CRC ((Action.Data with delta 6 => 0)) = Action.Data (6) then
                  declare
                     Kind  : Parameter_Kind;
                     Found : Boolean;
                  begin
                     Find_Parameter (Self, Action.Data (7), Kind, Found);

                     if Found and then not Self.Change_Set (Kind) then
                        if Self.State.Left = 255 then
                           Self.State.Left := Action.Data (5);
                        end if;

                        Self.Change_Set (Kind) := True;

                        Self.Changed := Self.Changed + 1;

                        Set_Parameter_Value
                          (DB,
                           Kind,
                           (if Kind in Self.Bitmask'Range
                              and then Self.Bitmask (Kind).Offset /= 0
                            then Get_Parameter_Value (DB, Kind) +
                              To_Value (Action.Data)
                            else To_Value (Action.Data)));
                     end if;

                     Continue_Or_Finish;
                  end;
               else
                  Continue_Log_Read;
               end if;

            else --  Bitmask record

               declare
                  Kind  : Parameter_Kind;
                  Found : Boolean;
                  Count : constant Natural := Count_Zeros (Action.Data (1 .. 7));
               begin
                  Find_Parameter (Self, Action.Data (8), Kind, Found);

                  if Found
                    and then Kind in Self.Bitmask'Range
                    and then not Self.Change_Set (Kind)
                  then
                     if Self.Bitmask (Kind).Offset = 0 then
                        --  Remember last bitmask record
                        Self.Bitmask (Kind) :=
                          (Offset => Self.State.Offset,
                           Zeros  => Interfaces.Unsigned_8 (Count));
                     end if;

                     Set_Parameter_Value
                       (DB,
                        Kind,
                        Get_Parameter_Value (DB, Kind) +
                          To_Parameter_Value (Count));
                  end if;

                  Continue_Log_Read;
               end;
            end if;

            pragma Assert (Is_Consistent (Self));  --  Proof hint

         when Read_File_Blob =>
            declare
               Kind   : constant Parameter_Kind := Self.State.File_Name;
               Blob   : constant Interfaces.Unsigned_32 := Self.State.Blob;
               Length : constant Interfaces.Unsigned_16 :=
                 To_Unsigned_16 (Action.Data (1), Action.Data (2));
            begin
               if Action.Data (8) = 16#3F#
                 and then Length <= Max_File_Size
                 and then Blob >= Header_Size
                 and then Blob <= Self.Next_Blob
                 and then Align_8 (Length) + 8 <= Self.Next_Blob - Blob
               then
                  --  A closed blob inside the blob area: publish the file
                  Self.Change_Set (Kind) := True;
                  Self.Changed := Self.Changed + 1;

                  Set_File_Metadata (DB, Kind, Blob + 8, Length);

                  Self.State :=
                    (Kind   => Read_Log,
                     Offset => Self.State.Offset,
                     Left   => Self.State.Left);

                  Continue_Or_Finish;
               else
                  --  The power was lost before Close_File finished. Mark the
                  --  file record abandoned (clear bit 0 of Flags), so it never
                  --  refers to a blob written later at the same offset. Erased
                  --  bytes of the write leave the record unchanged.
                  Action :=
                    (Write, 4, Self.State.Offset, [255, 16#FE#, 255, 255]);

                  Self.State :=
                    (Kind   => Abandon_File,
                     Offset => Self.State.Offset,
                     Left   => Self.State.Left);
               end if;
            end;

            pragma Assert (Is_Consistent (Self));  --  Proof hint

         when Abandon_File =>
            --  The file record is abandoned, look for an older version
            Self.State :=
              (Kind   => Read_Log,
               Offset => Self.State.Offset,
               Left   => Self.State.Left);

            Continue_Log_Read;

            pragma Assert (Is_Consistent (Self));  --  Proof hint

         when Write_Name =>
            --  Start reading the log backward
            Self.State :=
              (Kind   => Read_Log,
               Offset => Self.Next_Log,
               Left   => 255);

            Continue_Log_Read;

            --  Write missing parameter names (may change state/action!!!)
            Write_Missing_Name;

            pragma Assert (Is_Consistent (Self));  --  Proof hint

         when Write_Value =>
            if not Self.Change_Set (Self.State.Name) then
               Self.Change_Set (Self.State.Name) := True;
               Self.Changed := Self.Changed + 1;
            end if;

            Set_Parameter_Value (DB, Self.State.Name, Self.State.Value);

            Action :=
              (Write,
               Size   => Record_Size,
               Offset => Self.Next_Log,
               Data   => Ordinary_Record
                 (Self.Index (Self.State.Name),
                  Self.State.Value,
                  Self.Changed));

            Self.Next_Log := Self.Next_Log - Record_Size;

            Self.State := (Kind => Ready);

            pragma Assert (Is_Consistent (Self));  --  Proof hint
            return;  --  Proof hint: the postcondition is checked here

         when Increment_Value =>
            declare
               Kind : constant Parameter_Kind := Self.State.Name;
            begin
               Set_Parameter_Value
                 (DB,
                  Kind,
                  Get_Parameter_Value (DB, Kind) +
                      To_Parameter_Value (1));

               if Self.Bitmask (Kind).Offset = 0
                 or Self.Bitmask (Kind).Zeros = Max_Zeros
               then
                  Self.Bitmask (Kind) :=
                    (Offset => Self.Next_Log,
                     Zeros  => 0);

                  Self.Next_Log := Self.Next_Log - Record_Size;
               end if;

               Action :=
                 (Write,
                  Size   => Record_Size,
                  Offset => Self.Bitmask (Kind).Offset,
                  Data   => Bitmask_Record
                    (Self.Index (Kind),
                     Positive_Zero_Count (Self.Bitmask (Kind).Zeros + 1)));

               Self.Bitmask (Kind).Zeros := @ + 1;
               Self.State := (Kind => Ready);
            end;

            pragma Assert (Is_Consistent (Self));  --  Proof hint
            return;  --  Proof hint: the postcondition is checked here

         when File_Record =>
            if First_File <= Last_File then
               declare
                  Position : constant Interfaces.Unsigned_16 :=
                    Interfaces.Unsigned_16 (Self.Next_Blob / 8);

                  Flags : constant Byte :=
                    (if File_Exists (DB, Self.File.Name) then 255 else 253);

                  Data : Record_Data := [others => 255];
               begin
                  if not Self.Change_Set (Self.File.Name) then
                     Self.Change_Set (Self.File.Name) := True;
                     Self.Changed := Self.Changed + 1;
                  end if;

                  Data (1 .. 6) :=
                    [0,
                     Flags,
                     Low (Position),
                     High (Position),
                     Self.Changed,
                     Self.Index (Self.File.Name)];

                  Data (1) := CRC (Data);
                  Action := (Write, 8, Self.Next_Log, Data);
                  Self.Next_Log := Self.Next_Log - 8;
                  Self.Next_Blob := Self.File.Blob_Start + 8;
                  Self.State := (Kind => File_Header);
               end;
            end if;

            pragma Assert (Is_Consistent (Self));  --  Proof hint

         when File_Header =>
            Action :=
              (Write, 8, Self.File.Blob_Start, [1 .. 7 => 255, 8 => 16#7F#]);
            Self.State := (Kind => File_Data);

            pragma Assert (Is_Consistent (Self));  --  Proof hint

         when File_Data =>
            if Self.File.Buffered >= 8 then
               declare
                  Written : constant Natural :=
                    Natural (Self.File.File_Size) - Self.File.Buffered;
                  --  Payload bytes already sent to flash, a multiple of 8
               begin
                  Action :=
                    (Write, 8,
                     Self.File.Blob_Start + 8 + Interfaces.Unsigned_32 (Written),
                     Self.File.Buffer (1 .. 8));
               end;

               Self.File.Buffered := Self.File.Buffered - 8;
               Self.File.Buffer (1 .. Self.File.Buffered) :=
                 Self.File.Buffer (9 .. 8 + Self.File.Buffered);
            else
               Action := No_Action;
               Self.State := (Kind => Ready);
            end if;

            pragma Assert (Is_Consistent (Self));  --  Proof hint

         when File_Padding =>
            --  Pad the last partial 8-byte word with erased-flash value.
            Self.File.Buffer (Self.File.Buffered + 1 .. 8) :=
              [others => 255];

            Action :=
              (Write, 8, Self.Next_Blob - 8, Self.File.Buffer (1 .. 8));

            Self.File.Buffered := 0;
            Self.State := (Kind => File_Length_CRC);

            pragma Assert (Is_Consistent (Self));  --  Proof hint

         when File_Length_CRC =>
            declare
               Length : constant Interfaces.Unsigned_16 :=
                 Interfaces.Unsigned_16 (Self.File.File_Size);

               Checksum : Interfaces.Unsigned_16;
            begin
               --  Append length to the streamed payload CRC: its final value
               --  is only known on Close, without rereading the whole file.
               Update (Self.File.File_CRC, Low (Length));
               Update (Self.File.File_CRC, High (Length));
               Checksum := Value (Self.File.File_CRC);
               Action :=
                 (Write, 4, Self.File.Blob_Start,
                  [Low (Length), High (Length), Low (Checksum),
                   High (Checksum)]);
               Self.State := (Kind => File_Marker);
            end;

            pragma Assert (Is_Consistent (Self));  --  Proof hint

         when File_Marker =>
            Action :=
              (Write, 4, Self.File.Blob_Start + 4, [255, 255, 255, 16#3F#]);
            Self.State := (Kind => File_Complete);

            pragma Assert (Is_Consistent (Self));  --  Proof hint

         when File_Complete =>
            if First_File <= Last_File then
               Set_File_Metadata
                 (DB,
                  Self.File.Name,
                  Self.File.Blob_Start + 8,
                  Self.File.File_Size);
               Self.File := (Opened => False);
               Action := No_Action;
               Self.State := (Kind => Ready);
            end if;

            pragma Assert (Is_Consistent (Self));  --  Proof hint

         when Ready | Error =>
            Action := No_Action;
            pragma Assert (Is_Consistent (Self));  --  Proof hint
      end case;
   end Process_IO;

   --------------
   -- To_Bytes --
   --------------

   function To_Bytes (Text : String) return Name_Data is
     ([for J in Name_Data'Range => Character'Pos (Text (Text'First + (J - 1)))]);

   ---------------
   -- To_String --
   ---------------

   function To_String (Data : Name_Data) return String is
     ([for J in Data'Range => Character'Val (Data (J))]);

   --------------
   -- To_Value --
   --------------

   function To_Value (Data : Byte_Array) return Parameter_Value is
      function To_Parameter is
        new Ada.Unchecked_Conversion (Interfaces.Unsigned_32, Parameter_Value);

      Item : constant Interfaces.Unsigned_32 :=
        Interfaces.Unsigned_32 (Data (Data'First))
        + Interfaces.Unsigned_32 (Data (Data'First + 1)) * 2 ** 8
        + Interfaces.Unsigned_32 (Data (Data'First + 2)) * 2 ** 16
        + Interfaces.Unsigned_32 (Data (Data'First + 3)) * 2 ** 24;
   begin
      return To_Parameter (Item);
   end To_Value;

   ----------------
   -- Write_File --
   ----------------

   procedure Write_File
     (Self : in out Volume; Data : Byte_Array)
   is
      Start    : constant Natural := Self.File.Buffered;
      New_Size : constant Natural :=
        Natural (Self.File.File_Size) + Data'Length;
      Old_Next : constant Interfaces.Unsigned_32 := Self.Next_Blob
        with Ghost;
      Capacity : constant Interfaces.Unsigned_32 :=
        (Self.Next_Log - Self.File.Blob_Start - 8) / 8 * 8
        with Ghost;
      --  Largest aligned payload that fits before Next_Log
   begin
      Lemma_File_Space_Left (Self);

      Self.File.File_Size := Interfaces.Unsigned_16 (New_Size);
      pragma Assert (Natural (Self.File.File_Size) = New_Size);

      if Data'Length > 0 then
         Lemma_Align_8_Below (Self.File.File_Size, Capacity);
      end if;

      Self.Next_Blob :=
        Self.File.Blob_Start + 8 + Align_8 (Self.File.File_Size);

      pragma Assert (Data'Length > 0 or else Self.Next_Blob = Old_Next);
      pragma Assert (Self.Next_Blob <= Flash_Size - Record_Size);

      declare
         Buffer : File_Buffer := Self.File.Buffer;
         CRC    : CRC_Context := Self.File.File_CRC;
      begin
         for J in Data'Range loop
            Buffer (Start + 1 + (J - Data'First)) := Data (J);
            Update (CRC, Data (J));
         end loop;

         Self.File.Buffer := Buffer;
         Self.File.File_CRC := CRC;
      end;

      Self.File.Buffered := Start + Data'Length;
      Self.State := (Kind => File_Data);
   end Write_File;

end Config_FS.Volumes;
