brace = "#{"}"}"
puts brace
percent_brace = "#{%q(})}"
puts percent_brace

commented = "#{
  29 # } inside a comment is not the interpolation close
}"
puts commented

interleaved = "#{
  1 + # } in a comment between the operator and operand
  2
}"
puts interleaved

begun = "#{begin 23 end}"
puts begun
