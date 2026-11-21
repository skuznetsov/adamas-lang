value = 0
message = "#{
  value = 7 # } in this comment is not the interpolation close
}"
puts message
puts value

cleanup = 0
result = "#{23 ensure cleanup = 17}"
puts result
puts cleanup

rescue_cleanup = 0
rescue_result = "#{23 rescue 29 ensure rescue_cleanup = 29}"
puts rescue_result
puts rescue_cleanup

stacked_cleanup = 0
stacked_result = "#{23 rescue 29 ensure stacked_cleanup = 37}"
puts stacked_result
puts stacked_cleanup

block_cleanup = 0
block = "#{begin
  29
ensure
  block_cleanup = 31
end}"
puts block
puts block_cleanup

group_cleanup = 0
group_result = "#{(41 rescue 43 ensure group_cleanup = 47) if true}"
puts group_result
puts group_cleanup
