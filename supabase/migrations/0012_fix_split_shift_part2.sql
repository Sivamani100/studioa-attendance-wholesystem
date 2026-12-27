-- 0012_fix_split_shift_part2.sql
-- Populate missing second block (16:00-20:00) on Split Field Shift.

update public.shifts
set split_start_2 = '16:00',
    split_end_2 = '20:00'
where shift_type = 'split'
  and split_start_2 is null
  and split_end_2 is null;

