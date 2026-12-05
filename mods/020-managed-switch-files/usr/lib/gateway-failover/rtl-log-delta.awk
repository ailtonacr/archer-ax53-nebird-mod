# Require the complete previous snapshot to remain an exact prefix.
# Ring wrap, truncation or unexpected interleaving is not accepted.
FILENAME==ARGV[1]{before[++n]=$0;next}
FILENAME==ARGV[2]{
    ++m
    if(m<=n){if($0!=before[m])bad=1}
    else if(m-n<=8)delta[m-n]=$0
}
END{
    if(bad||n==0||m<=n||m-n>8)exit 1
    for(i=1;i<=m-n;i++)print delta[i]
}
