--  SPDX-FileCopyrightText: 2026 Max Reznik <reznikmm@gmail.com>
--
--  SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception

with Trendy_Test;

package Test_Journal is

   procedure Single_Update (T : in out Trendy_Test.Operation'Class);
   procedure Several_Updates (T : in out Trendy_Test.Operation'Class);
   procedure Increments (T : in out Trendy_Test.Operation'Class);
   procedure Increments_And_Updates (T : in out Trendy_Test.Operation'Class);
   procedure Upgrade (T : in out Trendy_Test.Operation'Class);
   procedure Wrong_Bitmask_Value (T : in out Trendy_Test.Operation'Class);

   procedure File_Writes (T : in out Trendy_Test.Operation'Class);

   procedure Journal_Bounds (T : in out Trendy_Test.Operation'Class);

end Test_Journal;
