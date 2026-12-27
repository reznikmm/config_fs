--  SPDX-FileCopyrightText: 2026 Max Reznik <reznikmm@gmail.com>
--
--  SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception

with Trendy_Test;

package Test_Volumes is

   procedure Test_Format_Empty_Flash
     (Op : in out Trendy_Test.Operation'Class);

   procedure Test_Remount_Parameters
     (Op : in out Trendy_Test.Operation'Class);

   procedure Test_Remount_Bitmask
     (Op : in out Trendy_Test.Operation'Class);

   procedure Test_Remount_File
     (Op : in out Trendy_Test.Operation'Class);

   procedure Test_No_Space
     (Op : in out Trendy_Test.Operation'Class);

   procedure Test_Power_Loss
     (Op : in out Trendy_Test.Operation'Class);
   --  Cut the power after every write of a scenario, remount and check

end Test_Volumes;
