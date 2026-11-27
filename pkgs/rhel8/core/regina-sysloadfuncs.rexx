/* Verify dynamic loading of the standard Regina utility library. */
result = rxfuncadd('sysloadfuncs', 'rexxutil', 'sysloadfuncs')
if result <> 0 then do
  say 'regina-sysloadfuncs=rxfuncadd-failed rc='result
  say 'regina-sysloadfuncs=detail 'rxfuncerrmsg()
  exit 1
end
call sysloadfuncs
say 'regina-sysloadfuncs=pass'
exit 0
