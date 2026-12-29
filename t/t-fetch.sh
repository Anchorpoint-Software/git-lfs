#!/usr/bin/env bash

. "$(dirname "$0")/testlib.sh"

contents="a"
contents_oid=$(calc_oid "$contents")
b="b"
b_oid=$(calc_oid "$b")
reponame="$(basename "$0" ".sh")"

begin_test "init for fetch tests"
(
  set -e

  setup_remote_repo "$reponame"

  clone_repo "$reponame" repo

  git lfs track "*.dat" 2>&1 | tee track.log
  grep "Tracking \"\*.dat\"" track.log


  printf "%s" "$contents" > a.dat
  git add a.dat
  git add .gitattributes
  git commit -m "add a.dat" 2>&1 | tee commit.log
  grep "main (root-commit)" commit.log
  grep "2 files changed" commit.log
  grep "create mode 100644 a.dat" commit.log
  grep "create mode 100644 .gitattributes" commit.log

  [ "a" = "$(cat a.dat)" ]

  assert_local_object "$contents_oid" 1

  refute_server_object "$reponame" "$contents_oid"

  git push origin main 2>&1 | tee push.log
  grep "Uploading LFS objects: 100% (1/1), 1 B" push.log
  grep "main -> main" push.log

  assert_server_object "$reponame" "$contents_oid"

  # Add an empty file
  touch empty.dat
  git add empty.dat
  git commit -m 'empty'

  # Add a file in a different branch
  git checkout -b newbranch
  printf "%s" "$b" > b.dat
  git add b.dat
  git commit -m "add b.dat"
  assert_local_object "$b_oid" 1

  git push origin newbranch
  assert_server_object "$reponame" "$b_oid"

  # These clones are used for subsequent tests
  clone_repo "$reponame" clone
  git clone --shared "$TRASHDIR/clone" "$TRASHDIR/shared"
)
end_test

begin_test "fetch"
(
  set -e
  cd clone
  rm -rf .git/lfs/objects

  git lfs fetch --dry-run 2>&1 | tee fetch.log
  grep "fetch $contents_oid => a\.dat" fetch.log
  refute_local_object "$contents_oid"

  git lfs fetch
  assert_local_object "$contents_oid" 1

  git lfs fsck 2>&1 | tee fsck.log
  grep "Git LFS fsck OK" fsck.log

  git lfs fetch --dry-run 2>&1 | tee fetch.log
  grep "fetch .* => a\.dat" fetch.log && exit 1 || true
)
end_test

begin_test "fetch --json"
(
  set -e
  cd clone
  rm -rf .git/lfs/objects

  git lfs fetch --dry-run --json | tee fetch-dry-run.json
  git lfs fetch --json | tee fetch.json
  assert_local_object "$contents_oid" 1
  cat > expected.json <<-EOF
{
 "transfers": [
  {
   "name": "a.dat",
   "oid": "$contents_oid",
   "size": 1,
   "actions": {
    "download": {
     "href": "$GITSERVER/storage/$contents_oid?r=$reponame",
     "expires_at": "0001-01-01T00:00:00Z"
    }
   },
   "path": "$(native_path_escaped "$(local_object_path "$contents_oid")")"
  }
 ]
}
EOF
  diff -u expected.json fetch-dry-run.json
  diff -u expected.json fetch.json

  git lfs fetch --json | tee fetch.json
  cat > expected.json <<-EOF
{
 "transfers": []
}
EOF
  diff -u expected.json fetch.json
)
end_test

begin_test "fetch --refetch"
(
  set -e
  cd clone
  rm -rf .git/lfs/objects

  git lfs fetch
  assert_local_object "$contents_oid" 1

  corrupt_local_object "$contents_oid"
  refute_local_object "$contents_oid" 1

  git lfs fetch --refetch
  assert_local_object "$contents_oid" 1

  git lfs fsck 2>&1 | tee fsck.log
  grep "Git LFS fsck OK" fsck.log
)
end_test

begin_test "fetch (shared repository)"
(
  set -e
  cd shared
  rm -rf .git/lfs/objects

  git lfs fetch 2>&1 | tee fetch.log
  grep "Could not scan" fetch.log && exit 1
  assert_local_object "$contents_oid" 1

  git lfs fsck 2>&1 | tee fsck.log
  grep "Git LFS fsck OK" fsck.log
)
end_test

begin_test "fetch with remote"
(
  set -e
  cd clone
  rm -rf .git/lfs/objects

  git lfs fetch origin
  assert_local_object "$contents_oid" 1
  refute_local_object "$b_oid" 1

  git lfs fsck 2>&1 | tee fsck.log
  grep "Git LFS fsck OK" fsck.log
)
end_test

begin_test "fetch with remote and branches"
(
  set -e
  cd clone

  git checkout newbranch
  git checkout main

  rm -rf .git/lfs/objects

  git lfs fetch origin main newbranch --dry-run 2>&1 | tee fetch.log
  grep "fetch $contents_oid => a\.dat" fetch.log
  grep "fetch $b_oid => b\.dat" fetch.log
  refute_local_object "$contents_oid"
  refute_local_object "$b_oid"

  git lfs fetch origin main newbranch
  assert_local_object "$contents_oid" 1
  assert_local_object "$b_oid" 1

  git lfs fsck 2>&1 | tee fsck.log
  grep "Git LFS fsck OK" fsck.log

  git lfs fetch origin main newbranch --dry-run | tee fetch.log
  grep "fetch .* => [ab]\.dat" fetch.log && exit 1 || true
)
end_test

begin_test "fetch --json with remote and branches"
(
  set -e
  cd clone

  git checkout newbranch
  git checkout main

  rm -rf .git/lfs/objects

  git lfs fetch origin main newbranch --json --dry-run | tee fetch-dry-run.json
  refute_local_object "$contents_oid"
  refute_local_object "$b_oid"

  git lfs fetch origin main newbranch --json | tee fetch.json
  assert_local_object "$contents_oid" 1
  assert_local_object "$b_oid" 1

  # Check the JSON output, without enforcing order between a.dat and b.dat
  expected_a='{
   "name": "a.dat",
   "oid": "'$contents_oid'",
   "size": 1,
   "actions": {
    "download": {
     "href": "'$GITSERVER'/storage/'$contents_oid'?r='$reponame'",
     "expires_at": "0001-01-01T00:00:00Z"
    }
   },
   "path": "'$(native_path_escaped "$(local_object_path "$contents_oid")")'"
  }'
  expected_b='{
   "name": "b.dat",
   "oid": "'$b_oid'",
   "size": 1,
   "actions": {
    "download": {
     "href": "'$GITSERVER'/storage/'$b_oid'?r='$reponame'",
     "expires_at": "0001-01-01T00:00:00Z"
    }
   },
   "path": "'$(native_path_escaped "$(local_object_path "$b_oid")")'"
  }'
  cat > expected-a-b.json <<-EOF
{
 "transfers": [
  $expected_a,
  $expected_b
 ]
}
EOF
  cat > expected-b-a.json <<-EOF
{
 "transfers": [
  $expected_b,
  $expected_a
 ]
}
EOF
  diff -u expected-a-b.json fetch-dry-run.json || diff -u expected-b-a.json fetch-dry-run.json || exit 1
  diff -u expected-a-b.json fetch.json || diff -u expected-b-a.json fetch-dry-run.json || exit 1
)
end_test

begin_test "fetch --refetch with remote and branches"
(
  set -e
  cd clone

  git checkout newbranch
  git checkout main

  rm -rf .git/lfs/objects

  git lfs fetch origin main newbranch
  assert_local_object "$contents_oid" 1
  assert_local_object "$b_oid" 1

  corrupt_local_object "$contents_oid"
  corrupt_local_object "$b_oid"
  refute_local_object "$contents_oid" 1
  refute_local_object "$b_oid" 1

  git lfs fetch --refetch --json origin main newbranch | tee fetch.json
  assert_local_object "$contents_oid" 1
  assert_local_object "$b_oid" 1

  # check that we did not fetch a.dat twice
  [ 1 -eq $(grep -c '"name": "a.dat"' fetch.json) ]
  git lfs fsck 2>&1 | tee fsck.log
  grep "Git LFS fsck OK" fsck.log
)
end_test

begin_test "fetch with main commit sha1"
(
  set -e
  cd clone
  rm -rf .git/lfs/objects

  main_sha1=$(git rev-parse main)
  git lfs fetch origin "$main_sha1"
  assert_local_object "$contents_oid" 1
  refute_local_object "$b_oid" 1

  git lfs fsck 2>&1 | tee fsck.log
  grep "Git LFS fsck OK" fsck.log
)
end_test

begin_test "fetch with newbranch commit sha1"
(
  set -e
  cd clone
  rm -rf .git/lfs/objects

  newbranch_sha1=$(git rev-parse newbranch)
  git lfs fetch origin "$newbranch_sha1"
  assert_local_object "$contents_oid" 1
  assert_local_object "$b_oid" 1

  git lfs fsck 2>&1 | tee fsck.log
  grep "Git LFS fsck OK" fsck.log
)
end_test

begin_test "fetch with include filters in gitconfig"
(
  set -e
  cd clone
  rm -rf .git/lfs/objects

  git config "lfs.fetchinclude" "a*"
  git lfs fetch origin main newbranch
  assert_local_object "$contents_oid" 1
  refute_local_object "$b_oid"

  git lfs fsck 2>&1 | tee fsck.log
  grep "Git LFS fsck OK" fsck.log
)
end_test

begin_test "fetch with exclude filters in gitconfig"
(
  set -e

  cd clone
  git config --unset "lfs.fetchinclude"
  rm -rf .git/lfs/objects

  git config "lfs.fetchexclude" "a*"
  git lfs fetch origin main newbranch
  refute_local_object "$contents_oid"
  assert_local_object "$b_oid" 1

  git lfs fsck 2>&1 | tee fsck.log
  grep "Git LFS fsck OK" fsck.log
)
end_test

begin_test "fetch with include/exclude filters in gitconfig"
(
  set -e
  cd clone
  rm -rf .git/lfs/objects
  git config --unset "lfs.fetchexclude"

  git config "lfs.fetchinclude" "a*,b*"
  git config "lfs.fetchexclude" "c*,d*"
  git lfs fetch origin main newbranch
  assert_local_object "$contents_oid" 1
  assert_local_object "$b_oid" 1

  rm -rf .git/lfs/objects
  git config "lfs.fetchinclude" "c*,d*"
  git config "lfs.fetchexclude" "a*,b*"
  git lfs fetch origin main newbranch
  refute_local_object "$contents_oid"
  refute_local_object "$b_oid"
)
end_test

begin_test "fetch with include filter in cli"
(
  set -e
  cd clone
  git config --unset "lfs.fetchinclude"
  git config --unset "lfs.fetchexclude"
  rm -rf .git/lfs/objects

  git lfs fetch --include="a*" origin main newbranch
  assert_local_object "$contents_oid" 1
  refute_local_object "$b_oid"
)
end_test

begin_test "fetch with exclude filter in cli"
(
  set -e
  cd clone
  rm -rf .git/lfs/objects
  git lfs fetch --exclude="a*" origin main newbranch
  refute_local_object "$contents_oid"
  assert_local_object "$b_oid" 1
)
end_test

begin_test "fetch with include/exclude filters in cli"
(
  set -e
  cd clone
  rm -rf .git/lfs/objects
  git lfs fetch -I "a*,b*" -X "c*,d*" origin main newbranch
  assert_local_object "$contents_oid" 1
  assert_local_object "$b_oid" 1

  rm -rf .git/lfs/objects
  git lfs fetch --include="c*,d*" --exclude="a*,b*" origin main newbranch
  refute_local_object "$contents_oid"
  refute_local_object "$b_oid"
)
end_test

begin_test "fetch with include filter overriding exclude filter"
(
  set -e
  cd clone
  rm -rf .git/lfs/objects
  git config lfs.fetchexclude "b*"
  git lfs fetch -I "b.dat" -X "" origin main newbranch
  assert_local_object "$b_oid" "1"
)
end_test

begin_test "fetch with missing object"
(
  set -e
  cd clone
  git config --unset lfs.fetchexclude
  rm -rf .git/lfs/objects

  delete_server_object "$reponame" "$b_oid"
  refute_server_object "$reponame" "$b_oid"

  # should return non-zero, but should also download all the other valid files too
  set +e
  git lfs fetch origin main newbranch
  fetch_exit=$?
  set -e
  [ "$fetch_exit" != "0" ]
  assert_local_object "$contents_oid" 1
  refute_local_object "$b_oid"
)
end_test

begin_test "fetch does not crash on empty key files"
(
  set -e
  cd clone
  rm -rf .git/lfs/objects

  git config --local http.sslKey /dev/null
  git config --local http.sslCert /dev/null

  git lfs fetch origin main 2>&1 | tee fetch.log
  grep "Error decoding PEM block" fetch.log
  
  # Clean up the config so it doesn't affect subsequent tests
  git config --local --unset http.sslKey
  git config --local --unset http.sslCert
)
end_test

begin_test "fetch-all"
(
  set -e

  reponame="fetch-all"
  setup_remote_repo "$reponame"

  clone_repo "$reponame" "$reponame"

  git lfs track "*.dat" 2>&1 | tee track.log
  grep "Tracking \"\*.dat\"" track.log

  NUMFILES=12
  # generate content we'll use
  for ((a=0; a < NUMFILES ; a++))
  do
    content[$a]="filecontent$a"
    oid[$a]=$(calc_oid "${content[$a]}")
  done

  echo "[
  {
    \"CommitDate\":\"$(get_date -180d)\",
    \"Files\":[
      {\"Filename\":\"file1.dat\",\"Size\":${#content[0]}, \"Data\":\"${content[0]}\"},
      {\"Filename\":\"file2.dat\",\"Size\":${#content[1]}, \"Data\":\"${content[1]}\"}]
  },
  {
    \"NewBranch\":\"branch1\",
    \"CommitDate\":\"$(get_date -140d)\",
    \"Files\":[
      {\"Filename\":\"file3.dat\",\"Size\":${#content[2]}, \"Data\":\"${content[2]}\"}]
  },
  {
    \"ParentBranches\":[\"main\"],
    \"CommitDate\":\"$(get_date -100d)\",
    \"Files\":[
      {\"Filename\":\"file1.dat\",\"Size\":${#content[3]}, \"Data\":\"${content[3]}\"}]
  },
  {
    \"NewBranch\":\"remote_branch_only\",
    \"CommitDate\":\"$(get_date -80d)\",
    \"Files\":[
      {\"Filename\":\"file2.dat\",\"Size\":${#content[4]}, \"Data\":\"${content[4]}\"}]
  },
  {
    \"ParentBranches\":[\"main\"],
    \"CommitDate\":\"$(get_date -75d)\",
    \"Files\":[
      {\"Filename\":\"file4.dat\",\"Size\":${#content[5]}, \"Data\":\"${content[5]}\"}]
  },
  {
    \"NewBranch\":\"tag_only\",
    \"Tags\":[\"tag1\"],
    \"CommitDate\":\"$(get_date -70d)\",
    \"Files\":[
      {\"Filename\":\"file4.dat\",\"Size\":${#content[6]}, \"Data\":\"${content[6]}\"}]
  },
  {
    \"ParentBranches\":[\"main\"],
    \"CommitDate\":\"$(get_date -60d)\",
    \"Files\":[
      {\"Filename\":\"file1.dat\",\"Size\":${#content[7]}, \"Data\":\"${content[7]}\"}]
  },
  {
    \"NewBranch\":\"branch3\",
    \"CommitDate\":\"$(get_date -50d)\",
    \"Files\":[
      {\"Filename\":\"file4.dat\",\"Size\":${#content[8]}, \"Data\":\"${content[8]}\"}]
  },
  {
    \"CommitDate\":\"$(get_date -40d)\",
    \"ParentBranches\":[\"main\"],
    \"Files\":[
      {\"Filename\":\"file1.dat\",\"Size\":${#content[9]}, \"Data\":\"${content[9]}\"},
      {\"Filename\":\"file2.dat\",\"Size\":${#content[10]}, \"Data\":\"${content[10]}\"}]
  },
  {
    \"ParentBranches\":[\"main\"],
    \"CommitDate\":\"$(get_date -30d)\",
    \"Files\":[
      {\"Filename\":\"file4.dat\",\"Size\":${#content[11]}, \"Data\":\"${content[11]}\"}]
  }
  ]" | lfstest-testutils addcommits

  git push origin main
  git push origin branch1
  git push origin branch3
  git push origin remote_branch_only
  git push origin tag_only
  git push origin tag1
  for ((a=0; a < NUMFILES ; a++))
  do
    assert_server_object "$reponame" "${oid[$a]}"
  done

  # delete remote_branch_only and make sure that objects are downloaded even
  # though not checked out to a local branch (full backup always)
  git branch -D remote_branch_only

  # delete tag_only to make sure objects are downloaded when only reachable from tag
  git branch -D tag_only

  rm -rf .git/lfs/objects

  git lfs fetch --all origin
  for ((a=0; a < NUMFILES ; a++))
  do
    assert_local_object "${oid[$a]}" "${#content[$a]}"
  done

  rm -rf .git/lfs/objects

  # fetch all objects reachable from the main branch only
  git lfs fetch --all origin main
  for a in 0 1 3 5 7 9 10 11
  do
    assert_local_object "${oid[$a]}" "${#content[$a]}"
  done
  for a in 2 4 6 8
  do
    refute_local_object "${oid[$a]}"
  done

  rm -rf .git/lfs/objects

  # fetch all objects reachable from branch1 and tag1 only
  git lfs fetch --all origin branch1 tag1
  for a in 0 1 2 3 5 6
  do
    assert_local_object "${oid[$a]}" "${#content[$a]}"
  done
  for a in 4 7 8 9 10 11
  do
    refute_local_object "${oid[$a]}"
  done

  # Make a bare clone of the repository
  cd ..
  git clone --bare "$GITSERVER/$reponame" "$reponame-bare"
  cd "$reponame-bare"

  # Perform the same assertion as above, on the same data
  git lfs fetch --all origin
  for ((a=0; a < NUMFILES ; a++))
  do
    assert_local_object "${oid[$a]}" "${#content[$a]}"
  done

  rm -rf lfs/objects

  # fetch all objects reachable from the main branch only
  git lfs fetch --all origin main
  for a in 0 1 3 5 7 9 10 11
  do
    assert_local_object "${oid[$a]}" "${#content[$a]}"
  done
  for a in 2 4 6 8
  do
    refute_local_object "${oid[$a]}"
  done

  rm -rf lfs/objects

  # fetch all objects reachable from branch1 and tag1 only
  git lfs fetch --all origin branch1 tag1
  for a in 0 1 2 3 5 6
  do
    assert_local_object "${oid[$a]}" "${#content[$a]}"
  done
  for a in 4 7 8 9 10 11
  do
    refute_local_object "${oid[$a]}"
  done
)
end_test

begin_test "fetch: outside git repository"
(
  set +e
  git lfs fetch 2>&1 > fetch.log
  res=$?

  set -e
  if [ "$res" = "0" ]; then
    echo "Passes because $GIT_LFS_TEST_DIR is unset."
    exit 0
  fi
  [ "$res" = "128" ]
  grep "Not in a Git repository" fetch.log
)
end_test

begin_test "fetch with no origin remote"
(
  set -e

  reponame="fetch-no-remote"
  setup_remote_repo "$reponame"

  clone_repo "$reponame" no-remote-clone

  clone_repo "$reponame" no-remote-repo

  git lfs track "*.dat" 2>&1 | tee track.log
  grep "Tracking \"\*.dat\"" track.log

  contents="a"
  contents_oid=$(calc_oid "$contents")

  printf "%s" "$contents" > a.dat
  git add a.dat
  git add .gitattributes
  git commit -m "add a.dat" 2>&1 | tee commit.log
  grep "main (root-commit)" commit.log
  grep "2 files changed" commit.log
  grep "create mode 100644 a.dat" commit.log
  grep "create mode 100644 .gitattributes" commit.log

  [ "a" = "$(cat a.dat)" ]

  assert_local_object "$contents_oid" 1

  refute_server_object "$reponame" "$contents_oid"

  git push origin main 2>&1 | tee push.log
  grep "Uploading LFS objects: 100% (1/1), 1 B" push.log
  grep "main -> main" push.log


  # change to the clone's working directory
  cd ../no-remote-clone

  # pull commits & lfs
  git pull origin main 2>&1
  assert_local_object "$contents_oid" 1

  # now checkout detached HEAD so we're not tracking anything on remote
  git checkout --detach

  # delete lfs
  rm -rf .git/lfs

  # rename remote from 'origin' to 'something'
  git remote rename origin something

  # fetch should still pick this remote as in the case of no tracked remote,
  # and no origin, but only 1 remote, should pick the only one as default
  git lfs fetch
  assert_local_object "$contents_oid" 1
)
end_test

begin_test "fetch --prune"
(
  set -e

  reponame="fetch_prune"
  setup_remote_repo "remote_$reponame"

  clone_repo "remote_$reponame" "clone_$reponame"

  git lfs track "*.dat" 2>&1 | tee track.log
  grep "Tracking \"\*.dat\"" track.log

  content_head="HEAD content"
  content_commit2="Content for commit 2 (prune)"
  content_commit1="Content for commit 1 (prune)"
  oid_head=$(calc_oid "$content_head")
  oid_commit2=$(calc_oid "$content_commit2")
  oid_commit1=$(calc_oid "$content_commit1")

  echo "[
  {
    \"CommitDate\":\"$(get_date -50d)\",
    \"Files\":[
      {\"Filename\":\"file.dat\",\"Size\":${#content_commit1}, \"Data\":\"$content_commit1\"}]
  },
  {
    \"CommitDate\":\"$(get_date -35d)\",
    \"Files\":[
      {\"Filename\":\"file.dat\",\"Size\":${#content_commit2}, \"Data\":\"$content_commit2\"}]
  },
  {
    \"CommitDate\":\"$(get_date -25d)\",
    \"Files\":[
      {\"Filename\":\"file.dat\",\"Size\":${#content_head}, \"Data\":\"$content_head\"}]
  }
  ]" | lfstest-testutils addcommits

  # push all so no unpushed reason to not prune
  git push origin main

  # set no recents so max ability to prune
  git config lfs.fetchrecentrefsdays 0
  git config lfs.fetchrecentcommitsdays 0

  # delete HEAD object to prove that we still download something
  # also prune at the same time which will remove anything other than HEAD
  delete_local_object "$oid_head"
  git lfs fetch --prune
  assert_local_object "$oid_head" "${#content_head}"
  refute_local_object "$oid_commit1"
  refute_local_object "$oid_commit2"
)
end_test

begin_test "fetch raw remote url"
(
  set -e
  mkdir raw
  cd raw
  git init
  git lfs install --local --skip-smudge

  git remote add origin "$GITSERVER/$reponame"
  git pull origin main

  # LFS object not downloaded, pointer in working directory
  refute_local_object "$contents_oid"
  grep "$content_oid" a.dat

  git lfs fetch "$GITSERVER/$reponame"

  # LFS object downloaded, pointer still in working directory
  assert_local_object "$contents_oid" 1
  grep "$content_oid" a.dat
)
end_test

begin_test "fetch with invalid ref"
(
  set -e
  cd repo

  git lfs fetch origin jibberish >fetch.log 2>&1 && exit 1
  grep "Invalid ref argument" fetch.log
)
end_test

begin_test "fetch with invalid remote"
(
  set -e
  cd repo
  git lfs fetch not-a-remote 2>&1 | tee fetch.log
  grep "Invalid remote name" fetch.log
)
end_test

begin_test "fetch fails when LFS directory has wrong permissions"
(
  set -e

  # Windows lacks POSIX permissions.
  [ "$IS_WINDOWS" -eq 1 ] && exit 0

  # Root is exempt from permissions.
  [ "$(id -u)" -eq 0 ] && exit 0

  cd shared
  rm -rf .git/lfs/objects
  mkdir .git/lfs/objects
  chmod 400 .git/lfs/objects

  git lfs fetch 2>&1 | tee fetch.log
  grep "error trying to create local storage directory" fetch.log
)
end_test

begin_test "fetch with --stdin -I"
(
  set -e
  cd clone
  rm -rf .git/lfs/objects

  # Fetch only a.dat using include from stdin
  echo -e "a.dat\nflush" | git lfs fetch -I "" --stdin --dry-run 2>&1 | tee fetch.log
  grep "fetch $contents_oid => a\.dat" fetch.log

  # Verify empty.dat is not fetched (it's not in the include list)
  echo -e "a.dat\nflush" | git lfs fetch -I "" --stdin
  assert_local_object "$contents_oid" 1
)
end_test

begin_test "fetch with --stdin -X"
(
  set -e
  cd repo
  
  # Create another file to test exclusion
  printf "test" > test.dat
  git add test.dat
  git commit -m "add test.dat"
  test_oid=$(calc_oid "test")
  git push origin main
  
  cd ../clone
  git pull
  rm -rf .git/lfs/objects

  # Fetch all except test.dat using exclude from stdin
  echo -e "test.dat\nflush" | git lfs fetch -X "" --stdin --dry-run 2>&1 | tee fetch.log
  grep "fetch $contents_oid => a\.dat" fetch.log
  grep "fetch .* => test\.dat" fetch.log && exit 1 || true

  echo -e "test.dat\nflush" | git lfs fetch -X "" --stdin
  assert_local_object "$contents_oid" 1
  refute_local_object "$test_oid"
)
end_test

begin_test "fetch with --stdin -I -X"
(
  set -e
  
  # test.dat should already exist from previous test
  test_oid=$(calc_oid "test")
  
  # Now test in clone
  cd clone
  rm -rf .git/lfs/objects

  # Fetch with both include and exclude from stdin
  # Include *.dat, but exclude test.dat
  cat <<EOF | git lfs fetch -I "" -X "" --stdin --dry-run 2>&1 | tee fetch.log
*.dat
flush
test.dat
flush
EOF
  
  grep "fetch $contents_oid => a\.dat" fetch.log
  grep "fetch .* => test\.dat" fetch.log && exit 1 || true

  cat <<EOF | git lfs fetch -I "" -X "" --stdin
*.dat
flush
test.dat
flush
EOF
  
  assert_local_object "$contents_oid" 1
  refute_local_object "$test_oid"
)
end_test

begin_test "fetch --stdin requires -I or -X"
(
  set -e
  cd clone

  # --stdin without -I or -X should fail
  git lfs fetch --stdin 2>&1 | tee fetch.log
  grep "\-\-stdin flag requires \-\-include" fetch.log
)
end_test


# Creates a repository whose remote holds "a.dat", "b.dat" and "c.dat" while
# the local store is empty.
setup_stdin_pointer_repo() {
  local name="$1"
  setup_remote_repo "$name"
  clone_repo "$name" "$name"

  git lfs track "*.dat"
  printf "first" > a.dat
  printf "second" > b.dat
  printf "third" > c.dat
  git add .gitattributes a.dat b.dat c.dat
  git commit -m "add files"
  git push origin main

  rm -rf .git/lfs/objects
}

# Prints one record of the --stdin-pointer input: path, blob id, oid, size.
stdin_pointer() {
  local path="$1"
  local contents="$2"
  printf "%s\n%s\n%s\n%d\n" "$path" "$(git rev-parse --verify -q ":$path" || echo 0)" \
    "$(calc_oid "$contents")" "${#contents}"
}

# Waits until the file has at least the given number of "batch" events.
wait_for_batches() {
  local file="$1"
  local count="$2"
  local i
  for i in $(seq 1 300); do
    [ "$(grep -c '"event":"batch"' "$file")" -ge "$count" ] && return 0
    sleep 0.2
  done
  echo >&2 "fatal: no $count batch events in $file"
  return 1
}

begin_test "fetch --stdin-pointer --batch: two batches"
(
  set -e
  setup_stdin_pointer_repo "$reponame-stdin-batches"

  {
    stdin_pointer a.dat "first"
    echo "flush"
    stdin_pointer b.dat "second"
    echo "flush"
  } | git lfs fetch --stdin-pointer --batch 2>&1 | tee fetch.log

  [ "0" -eq "${PIPESTATUS[1]}" ]
  assert_local_object "$(calc_oid "first")" 5
  assert_local_object "$(calc_oid "second")" 6
)
end_test

begin_test "fetch --stdin-pointer --batch --report"
(
  set -e
  setup_stdin_pointer_repo "$reponame-stdin-report"

  first_oid="$(calc_oid "first")"
  unknown_oid="$(calc_oid "unknown")"
  third_oid="$(calc_oid "third")"

  # The second batch is only written once the first one has been answered, so
  # this also checks that each line is flushed while the process keeps running.
  : > report.log
  {
    stdin_pointer a.dat "first"
    stdin_pointer unknown.dat "unknown"
    echo "flush"
    wait_for_batches report.log 1
    cp report.log first-batch.log
    stdin_pointer c.dat "third"
    stdin_pointer c.dat "third"
    echo "flush"
  } | git lfs fetch --stdin-pointer --batch --report > report.log 2> fetch.log

  [ "0" -eq "${PIPESTATUS[1]}" ]

  grep -v '"event":"progress"' first-batch.log > first.log
  [ "3" -eq "$(wc -l < first.log)" ]
  grep "^{\"event\":\"done\",\"oid\":\"$first_oid\"}$" first.log
  grep "^{\"event\":\"failed\",\"oid\":\"$unknown_oid\",\"message\":\".*does not exist.*\",\"status\":404}$" first.log
  [ '{"event":"batch","failed":1}' = "$(tail -n 1 first.log)" ]
  grep "^{\"event\":\"progress\",\"oid\":\"$first_oid\",\"done\":5,\"size\":5}$" first-batch.log

  grep -v '"event":"progress"' report.log | tail -n +4 > second.log
  [ "3" -eq "$(wc -l < second.log)" ]
  [ "2" -eq "$(grep -c "^{\"event\":\"done\",\"oid\":\"$third_oid\"}$" second.log)" ]
  [ '{"event":"batch","failed":0}' = "$(tail -n 1 second.log)" ]

  # nothing but events on stdout
  [ "0" -eq "$(grep -vc '^{"event":.*}$' report.log)" ]

  assert_local_object "$first_oid" 5
  assert_local_object "$third_oid" 5
  refute_local_object "$unknown_oid"
)
end_test

begin_test "fetch --report: an object that is already here"
(
  set -e
  setup_stdin_pointer_repo "$reponame-stdin-present"
  git lfs fetch
  first_oid="$(calc_oid "first")"
  assert_local_object "$first_oid" 5

  # no server is listening there, so any request would fail
  git config lfs.url "http://127.0.0.1:1/nothing"

  {
    stdin_pointer a.dat "first"
    echo "flush"
  } | GIT_TRACE=1 git lfs fetch --stdin-pointer --batch --report > report.log 2> fetch.log

  [ "0" -eq "${PIPESTATUS[1]}" ]
  printf '{"event":"done","oid":"%s"}\n{"event":"batch","failed":0}\n' "$first_oid" > expected.log
  diff -u expected.log report.log
  grep "tq: running as batched queue" fetch.log && exit 1
  grep "tq: sending batch" fetch.log && exit 1
  grep "HTTP: " fetch.log && exit 1 || true
)
end_test

begin_test "fetch --report: every failed object has its own message"
(
  set -e
  setup_stdin_pointer_repo "$reponame-stdin-errors"

  # the test server answers the first downloads of this content with status 500
  broken="storage-download-retry"
  printf "%s" "$broken" > d.dat
  git add d.dat
  git commit -m "add d.dat"
  git push origin main
  rm -rf .git/lfs/objects
  git config lfs.transfer.maxretries 1

  first_oid="$(calc_oid "first")"
  broken_oid="$(calc_oid "$broken")"
  unknown_oid="$(calc_oid "unknown")"
  zero_oid="$(calc_oid "zero")"
  empty_oid="$(calc_oid "")"

  : > report.log
  {
    stdin_pointer a.dat "first"
    stdin_pointer unknown.dat "unknown"
    stdin_pointer d.dat "$broken"
    stdin_pointer unknown-again.dat "unknown"
    stdin_pointer copy-of-a.dat "first"
    stdin_pointer empty.dat ""
    # size 0 although the ID is not that of the empty object
    printf "zero.dat\n0\n%s\n0\n" "$zero_oid"
    echo "flush"
    wait_for_batches report.log 1
    stdin_pointer a.dat "first"
    stdin_pointer copy-of-a.dat "first"
    echo "flush"
  } | git lfs fetch --stdin-pointer --batch --report > report.log 2> fetch.log

  [ "0" -eq "${PIPESTATUS[1]}" ]
  grep -v '"event":"progress"' report.log > events.log
  head -n 8 events.log > first.log
  tail -n +9 events.log > second.log

  [ "2" -eq "$(grep -c "\"done\",\"oid\":\"$first_oid\"" first.log)" ]
  [ "1" -eq "$(grep -c "\"done\",\"oid\":\"$empty_oid\"" first.log)" ]

  grep "\"failed\",\"oid\":\"$unknown_oid\"" first.log > unknown.log
  [ "2" -eq "$(wc -l < unknown.log)" ]
  [ "2" -eq "$(grep -c "$unknown_oid\] Object $unknown_oid does not exist" unknown.log)" ]
  grep -e "$broken_oid" -e "$zero_oid" unknown.log && exit 1

  grep "\"failed\",\"oid\":\"$broken_oid\"" first.log > broken.log
  [ "1" -eq "$(wc -l < broken.log)" ]
  grep "storage/$broken_oid" broken.log
  grep -e "$unknown_oid" -e "$zero_oid" -e "does not exist" broken.log && exit 1

  grep "\"failed\",\"oid\":\"$zero_oid\",\"message\":\".*$zero_oid\] Object $zero_oid does not exist" first.log
  [ '{"event":"batch","failed":4}' = "$(tail -n 1 first.log)" ]
  [ "2" -eq "$(grep -c '"status":404}$' unknown.log)" ]
  grep '"status":500}$' broken.log

  printf '{"event":"done","oid":"%s"}\n{"event":"done","oid":"%s"}\n{"event":"batch","failed":0}\n' \
    "$first_oid" "$first_oid" > expected.log
  diff -u expected.log second.log
)
end_test

begin_test "fetch --report without --batch: flush is not a separator"
(
  set -e
  setup_stdin_pointer_repo "$reponame-stdin-unbatched"
  first_oid="$(calc_oid "first")"

  printf "flush\n0\n%s\n5\n" "$first_oid" |
    git lfs fetch --stdin-pointer --report > report.log 2> fetch.log

  grep -v '"event":"progress"' report.log > events.log
  printf '{"event":"done","oid":"%s"}\n{"event":"batch","failed":0}\n' "$first_oid" > expected.log
  diff -u expected.log events.log
)
end_test

begin_test "fetch --report: refused credentials end the request"
(
  set -e
  setup_stdin_pointer_repo "$reponame-stdin-auth"
  first_oid="$(calc_oid "first")"

  # a helper which always answers, with a password the server answers with 401
  git config --replace-all credential.helper ""
  git config --add credential.helper '!f() { test "$1" = get && printf "username=user\npassword=rejected\n"; :; }; f'

  set +e
  {
    stdin_pointer a.dat "first"
    echo "flush"
  } | GIT_TRACE=1 timeout 60 git lfs fetch --stdin-pointer --batch --report > report.log 2> fetch.log
  res=${PIPESTATUS[1]}
  set -e

  [ "0" -eq "$res" ]
  grep "^{\"event\":\"failed\",\"oid\":\"$first_oid\",\"message\":\".*too many authentication attempts.*\",\"status\":401}$" report.log
  grep '{"event":"batch","failed":1}' report.log
  requests="$(grep -c "HTTP: POST" fetch.log)"
  [ "$requests" -le 5 ]
)
end_test

begin_test "fetch --report: done only for a complete object"
(
  set -e
  setup_stdin_pointer_repo "$reponame-stdin-truncated"
  first_oid="$(calc_oid "first")"

  # a truncated object which cannot be replaced
  dir=".git/lfs/objects/${first_oid:0:2}/${first_oid:2:2}"
  mkdir -p "$dir"
  printf "fi" > "$dir/$first_oid"
  chmod a-w "$dir/$first_oid"

  {
    stdin_pointer a.dat "first"
    echo "flush"
  } | git lfs fetch --stdin-pointer --batch --report > report.log 2> fetch.log
  chmod u+w "$dir/$first_oid"

  # Only Windows refuses to replace a read-only file.
  if [ "$IS_WINDOWS" -eq 1 ]; then
    grep "^{\"event\":\"failed\",\"oid\":\"$first_oid\",\"message\":\".*incomplete\"}$" report.log
    grep '{"event":"batch","failed":1}' report.log
  else
    grep "\"done\",\"oid\":\"$first_oid\"" report.log
    assert_local_object "$first_oid" 5
  fi
)
end_test

begin_test "fetch --report: neither a download nor an error for an object"
(
  set -e
  setup_stdin_pointer_repo "$reponame-stdin-no-action"
  oid="$(calc_oid "batch-no-action")"

  {
    stdin_pointer a.dat "batch-no-action"
    echo "flush"
  } | git lfs fetch --stdin-pointer --batch --report > report.log 2> fetch.log

  printf '{"event":"failed","oid":"%s","message":"[%s] Object is missing on the server","status":404}\n{"event":"batch","failed":1}\n' \
    "$oid" "$oid" > expected.log
  diff -u expected.log report.log
)
end_test

begin_test "fetch --report requires --stdin-pointer"
(
  set -e
  cd clone

  set +e
  git lfs fetch --report > report.log 2> fetch.log
  res=$?
  set -e

  [ "0" -ne "$res" ]
  [ ! -s report.log ]
  grep "\-\-report requires \-\-stdin-pointer" fetch.log
)
end_test
