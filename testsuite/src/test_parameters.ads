--  SPDX-FileCopyrightText: 2026 Max Reznik <reznikmm@gmail.com>
--
--  SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception

package Test_Parameters is
   --  Parameter name table: names are NUL padded 16-character strings

   subtype Parameter_Name is String (1 .. 16);

   function Z (Length : Positive) return String is
     [1 .. Length => ASCII.NUL];

   generic
      type Parameter_Kind is (<>);
      type Parameter_Name_Map is array (Parameter_Kind) of Parameter_Name;
      Parameter_Names : Parameter_Name_Map;
   package Generic_Parameters is

      function To_String (Kind : Parameter_Kind) return Parameter_Name is
        (Parameter_Names (Kind));

      procedure To_Parameter_Kind
        (Value   : String;
         Kind    : out Parameter_Kind;
         Success : out Boolean);

   end Generic_Parameters;

end Test_Parameters;
